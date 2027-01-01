import Foundation
import Combine

@MainActor
final class MonitorViewModel: ObservableObject {
    @Published private(set) var snapshot: MonitorSnapshot = MonitorSnapshot(
        items: [],
        totalRunningCount: 0,
        totalFinishedCount: 0,
        lastActiveAt: nil,
        sampledAt: Date()
    )
    @Published var expandedTaskID: String?
    @Published private(set) var quotasExpanded = false
    @Published private(set) var weeklySummary: [WeeklyQuota] = []
    private(set) var menuRows: [WeeklyQuota] = []
    var onMenuQuotaChanged: (() -> Void)?

    @Published private(set) var displayNow: Date = Date()
    @Published private(set) var pulsePhase: Bool = false
    @Published var isCollapsedToMenuBar: Bool = false {
        didSet {
            UserDefaults.standard.set(isCollapsedToMenuBar, forKey: Self.collapsedDefaultsKey)
            if !isCollapsedToMenuBar {
                if let latest = latestBackendSnapshot, snapshot != latest {
                    snapshot = latest
                }
                displayNow = Date()
                updateWeeklySummary(at: displayNow)
            }
            updateUIClockTimer()
            onVisibilityOrIndicatorChanged?()
        }
    }
    @Published var isPinnedOnTop: Bool = true {
        didSet {
            UserDefaults.standard.set(isPinnedOnTop, forKey: Self.pinnedDefaultsKey)
            onPinChanged?(isPinnedOnTop)
        }
    }

    var onVisibilityOrIndicatorChanged: (() -> Void)?
    var onPinChanged: ((Bool) -> Void)?
    var onPreferredHeightChanged: ((CGFloat) -> Void)?

    private static let collapsedDefaultsKey = "AIStatusMiniBoard.isCollapsedToMenuBar"
    private static let pinnedDefaultsKey = "AIStatusMiniBoard.isPinnedOnTop"

    private let pollQueue = DispatchQueue(label: "com.yuan.aistatus.detector", qos: .utility)
    nonisolated(unsafe) private let detector = ProcessAndSessionDetector()
    nonisolated(unsafe) private var consecutivePollFailures: Int = 0
    private var pollTimer: DispatchSourceTimer?
    private var uiClockTimer: Timer?
    private var tickCounter: Int = 0
    private var latestBackendSnapshot: MonitorSnapshot?

    init() {
        if UserDefaults.standard.object(forKey: Self.pinnedDefaultsKey) != nil {
            self.isPinnedOnTop = UserDefaults.standard.bool(forKey: Self.pinnedDefaultsKey)
        }
        if UserDefaults.standard.object(forKey: Self.collapsedDefaultsKey) != nil {
            self.isCollapsedToMenuBar = UserDefaults.standard.bool(forKey: Self.collapsedDefaultsKey)
        }
    }

    @Published private(set) var antigravityQuota: AntigravityQuota?
    @Published private(set) var quotaUnavailable = false
    private var quotaTask: Task<Void, Never>?
    private var nextQuotaRead = Date.distantPast

    private func refreshQuota(at now: Date, force: Bool = false) {
        guard latestBackendSnapshot?.antigravityAvailable == true, pollTimer != nil,
              quotaTask == nil, force || now >= nextQuotaRead else { return }
        quotaTask = Task { [weak self] in
            let value = await Task.detached(priority: .utility) {
                ProcessAndSessionDetector.readAntigravityQuota()
            }.value
            guard let self, !Task.isCancelled else { return }
            self.quotaTask = nil
            let previousHeight = self.preferredPanelHeight
            let finished = Date()
            self.nextQuotaRead = value?.nextRefresh ?? finished.addingTimeInterval(60)
            if let value {
                self.antigravityQuota = value
            } else if let last = self.antigravityQuota, finished.timeIntervalSince(last.sampledAt) >= 600 {
                self.antigravityQuota = nil
            }
            self.quotaUnavailable = value == nil
            self.updateWeeklySummary(at: finished)
            self.displayNow = finished
            if !self.isCollapsedToMenuBar && previousHeight != self.preferredPanelHeight {
                self.onPreferredHeightChanged?(self.preferredPanelHeight)
            }
        }
    }

    @Published private(set) var grokQuota: GrokQuota?
    @Published private(set) var grokUnavailable = false
    private var grokTask: Task<Void, Never>?
    private var nextGrokRead = Date.distantPast

    private func refreshGrok(at now: Date, force: Bool = false) {
        guard latestBackendSnapshot?.hasGrok == true else {
            grokTask?.cancel()
            grokTask = nil
            if grokQuota != nil { grokQuota = nil }
            if grokUnavailable { grokUnavailable = false }
            nextGrokRead = .distantPast
            return
        }
        guard pollTimer != nil, grokTask == nil, force || now >= nextGrokRead else { return }
        grokTask = Task { [weak self] in
            let value = await Task.detached(priority: .utility) {
                ProcessAndSessionDetector.readGrokQuota()
            }.value
            guard let self, !Task.isCancelled, self.latestBackendSnapshot?.hasGrok == true else { return }
            self.grokTask = nil
            let finished = Date()
            self.nextGrokRead = value?.nextRefresh ?? finished.addingTimeInterval(120)
            if let value {
                self.grokQuota = value
            } else if let last = self.grokQuota,
                      finished.timeIntervalSince(last.sampledAt) >= 600 ||
                      last.weekly.isExpired(at: finished, sampledAt: last.sampledAt) {
                self.grokQuota = nil
            }
            self.grokUnavailable = value == nil
            self.updateWeeklySummary(at: finished)
            if !self.isCollapsedToMenuBar { self.displayNow = finished }
        }
    }

    func start() {
        guard pollTimer == nil else { return }

        triggerPoll()

        let timer = DispatchSource.makeTimerSource(queue: pollQueue)
        timer.schedule(deadline: .now() + 2.0, repeating: 2.0, leeway: .milliseconds(300))
        timer.setEventHandler { [weak self] in
            self?.executePollOnQueue()
        }
        pollTimer = timer
        timer.resume()
        updateUIClockTimer()
    }

    func stop() {
        grokTask?.cancel()
        grokTask = nil
        nextGrokRead = .distantPast
        quotaTask?.cancel()
        quotaTask = nil
        nextQuotaRead = .distantPast
        pollTimer?.cancel()
        pollTimer = nil
        uiClockTimer?.invalidate()
        uiClockTimer = nil
    }

    func refreshNow() {
        detector.cloudPoller.refresh()
        detector.copilotPoller.refresh()
        triggerPoll()
        refreshQuota(at: Date(), force: true)
        refreshGrok(at: Date(), force: true)
    }

    private func triggerPoll() {
        pollQueue.async { [weak self] in
            self?.executePollOnQueue()
        }
    }

    nonisolated private func executePollOnQueue() {
        let now = Date()
        guard let result = detector.poll(now: now) else {
            consecutivePollFailures += 1
            // Retain previous valid snapshot across brief transient hiccups (<5 ticks), then clear stale tasks
            if consecutivePollFailures >= 5 {
                let fallbackEmpty = MonitorSnapshot(
                    items: [],
                    totalRunningCount: 0,
                    totalFinishedCount: 0,
                    lastActiveAt: nil,
                    sampledAt: now
                )
                Task { @MainActor [weak self] in
                    self?.applySnapshot(fallbackEmpty)
                }
            }
            return
        }
        consecutivePollFailures = 0
        Task { @MainActor [weak self] in
            self?.applySnapshot(result)
        }
    }

    /// Current indicator used by `NSStatusItem` even while SwiftUI view updates are paused in collapsed mode.
    var currentIndicator: OverallBoardIndicator {
        (latestBackendSnapshot ?? snapshot).indicator
    }

    private func applySnapshot(_ next: MonitorSnapshot) {
        let prevIndicator = currentIndicator
        let prevHeight = preferredPanelHeight
        latestBackendSnapshot = next
        if next.grokBotState == .monitorOffline || next.cloud.contains(where: { $0.state == .monitorOffline }) {
            MonitorBridge.ensureRunning()
        }
        refreshGrok(at: next.sampledAt)
        if next.antigravityAvailable {
            refreshQuota(at: next.sampledAt)
        } else if antigravityQuota != nil || quotaTask != nil || quotaUnavailable {
            quotaTask?.cancel()
            quotaTask = nil
            antigravityQuota = nil
            quotaUnavailable = false
            nextQuotaRead = .distantPast
        }
        if let id = expandedTaskID, !next.items.contains(where: { $0.id == id }) {
            expandedTaskID = nil
        }

        // Keep the menu balances current without publishing every hidden task or clock tick.
        updateWeeklySummary(at: next.sampledAt)
        if isCollapsedToMenuBar {
            if prevIndicator != next.indicator {
                onVisibilityOrIndicatorChanged?()
            }
            updateUIClockTimer()
            return
        }

        let structuralChanged =
            (snapshot.items != next.items) ||
            (snapshot.quota != next.quota) ||
            (snapshot.recognized != next.recognized) ||
            (snapshot.grokBotState != next.grokBotState) ||
            (snapshot.cloud != next.cloud) || (snapshot.grokRemote != next.grokRemote) ||
            (snapshot.usage != next.usage) || (snapshot.runningBrands != next.runningBrands) ||
            (snapshot.antigravityAvailable != next.antigravityAvailable) ||
            (snapshot.totalRunningCount != next.totalRunningCount) ||
            (snapshot.totalFinishedCount != next.totalFinishedCount) ||
            (snapshot.lastActiveAt != next.lastActiveAt)

        if structuralChanged {
            snapshot = next
        }

        func crossed(_ window: QuotaWindow?, sampledAt: Date) -> Bool {
            guard let window else { return false }
            return !window.isExpired(at: displayNow, sampledAt: sampledAt) &&
                window.isExpired(at: next.sampledAt, sampledAt: sampledAt)
        }
        let codexReset = next.quota.map { crossed($0.weekly, sampledAt: $0.sampledAt) } ?? false
        let agyReset = antigravityQuota.map { quota in
            quota.groups.contains { crossed($0.weekly, sampledAt: quota.sampledAt) || crossed($0.hourly, sampledAt: quota.sampledAt) }
        } ?? false
        let grokReset = grokQuota.map { crossed($0.weekly, sampledAt: $0.sampledAt) } ?? false
        if structuralChanged || codexReset || agyReset || grokReset || !next.items.isEmpty || next.sampledAt.timeIntervalSince(displayNow) >= 15.0 {
            displayNow = next.sampledAt
        }

        if prevIndicator != next.indicator {
            onVisibilityOrIndicatorChanged?()
        }

        let newHeight = preferredPanelHeight
        if abs(prevHeight - newHeight) >= 1.0 {
            onPreferredHeightChanged?(newHeight)
        }

        updateUIClockTimer()
    }

    /// Runs a lightweight 1s tick ONLY when floating panel is visible AND at least one task is actively running.
    /// Breathing halo toggles once every 2 ticks (gentle 1.8s breath cycle) for minimal WindowServer load.
    private func updateUIClockTimer() {
        let shouldTickEverySecond = !isCollapsedToMenuBar && snapshot.hasRunningTasks
        if shouldTickEverySecond {
            if uiClockTimer == nil {
                tickCounter = 0
                pulsePhase = true
                uiClockTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.displayNow = Date()
                        self.tickCounter += 1
                        if self.tickCounter % 2 == 0 {
                            self.pulsePhase.toggle()
                        }
                    }
                }
            }
        } else {
            uiClockTimer?.invalidate()
            uiClockTimer = nil
            if pulsePhase {
                pulsePhase = false
            }
        }
    }

    func toggleDetails(for id: String) {
        expandedTaskID = expandedTaskID == id ? nil : id
        onPreferredHeightChanged?(preferredPanelHeight)
    }

    private func updateWeeklySummary(at now: Date) {
        let latest = latestBackendSnapshot ?? snapshot
        let current = latest.weeklySummary(
            at: now, antigravity: antigravityQuota, agyUnavailable: quotaUnavailable,
            grok: grokQuota, grokUnavailable: grokUnavailable)
        let menu = latest.menuRows(current)
        let compact = menu.filter { !$0.values.isEmpty || $0.brand == .tool("Grok Build") || $0.brand == .tool("Grok Bot") }
        if compact != weeklySummary { weeklySummary = compact }
        guard menu != menuRows else { return }
        menuRows = menu
        if isCollapsedToMenuBar { onMenuQuotaChanged?() }
    }

    func toggleQuotas() {
        quotasExpanded.toggle()
        onPreferredHeightChanged?(preferredPanelHeight)
    }

    var quotaHeight: CGFloat {
        guard !weeklySummary.isEmpty || !snapshot.providers.isEmpty else { return 0 }
        if !quotasExpanded { return 32 }
        var rows: [CGFloat] = []
        if snapshot.quota?.weekly != nil { rows.append(18) }
        if snapshot.antigravityAvailable {
            if let quota = antigravityQuota { rows += quota.groups.map { _ in CGFloat(34) } }
            else { rows.append(18) }
        }
        if snapshot.hasGrok {
            let clients: CGFloat = snapshot.grokApps.isEmpty ? 0 : 22
            rows.append(18 + clients + (snapshot.grokBotState == .closed ? 0 : 22))
        }
        rows += snapshot.cloud.map { _ in CGFloat(18) }
        rows += snapshot.usage.values.map { CGFloat($0.count * 18) }
        if !snapshot.unmetered.isEmpty { rows.append(18) }
        return rows.isEmpty ? 0 : min(320, 28 + 12 + rows.reduce(0, +) + CGFloat(rows.count - 1) * 9)
    }

    var preferredPanelHeight: CGFloat {
        let quotaSpace = quotaHeight > 0 ? quotaHeight + 6 : 0
        guard !snapshot.items.isEmpty else { return 68 + quotaSpace }
        let rows = snapshot.items.reduce(CGFloat.zero) { $0 + $1.rowHeight }
        let gaps = CGFloat(snapshot.items.count - 1) * 5
        let base = min(42 + rows + gaps, 212) + quotaSpace
        guard let expanded = snapshot.items.first(where: { $0.id == expandedTaskID }) else { return base }
        return base + 4 + expanded.detailHeight
    }
}

extension AITaskItem {
    var rowHeight: CGFloat { metadataTag == nil ? 26 : 38 }

    var detailHeight: CGFloat {
        guard let usage = tokenUsage else { return 96 }
        return 150 + (usage.sessionTotalTokens == nil ? 0 : 20)
    }
}
