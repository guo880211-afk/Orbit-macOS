import Foundation
import CoreGraphics

enum ExecutorKind: String, Sendable, Equatable, CaseIterable {
    case antigravity = "反重力"
    case codex = "Codex"
    case other = "其他"

    var sortPriority: Int {
        switch self {
        case .antigravity: return 0
        case .codex: return 1
        case .other: return 2
        }
    }
}

enum TaskRunState: String, Sendable, Equatable {
    case running = "运行中"
    case justFinished = "刚完成"
    case idle = "空闲"

    var sortPriority: Int {
        switch self {
        case .running: return 0
        case .justFinished: return 1
        case .idle: return 2
        }
    }
}

enum SandboxAccessMode: Sendable, Equatable {
    case readOnly
    case workspaceWrite
    case fullAccess

    var shortLabel: String {
        switch self {
        case .readOnly: return "只读"
        case .workspaceWrite: return "读写"
        case .fullAccess: return "全权限"
        }
    }

    var detailedLabel: String {
        switch self {
        case .readOnly: return "只读 (read-only)"
        case .workspaceWrite: return "工作区可写 (workspace-write)"
        case .fullAccess: return "完全访问 (danger-full-access)"
        }
    }

    static func parse(_ raw: String) -> SandboxAccessMode? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "read-only": return .readOnly
        case "workspace-write": return .workspaceWrite
        case "danger-full-access": return .fullAccess
        default: return nil
        }
    }
}

struct CloudMonitor: Equatable, Sendable {
    let name: String
    let pid: Int32
    let enabled: Bool
    let state: GrokBotState

    var key: String { Self.key(name) }
    static func key(_ name: String) -> String { "Orbit.monitor." + name }
    var brand: String { name == "Cursor" ? "Cursor Agent" : name }
    var summary: String {
        guard enabled else { return "云端监测未开启" }
        switch state {
        case .disabled: return "云端监测未开启"
        case .monitorOffline: return "监测组件未连接"
        case .unsupported: return "无法核验应用身份或系统版本"
        case .excessAccess: return "请撤销整机权限"
        case .needsAccess: return "需要单项授权"
        case .unavailable, .closed: return "未读到任务列表"
        case .idle: return "列表空闲"
        case .working(let count): return "列表中 \(count) 项运行"
        }
    }
}

/// A single plan pool, shared by Grok Bot and Build on the same subscription.
/// "usedPercent" reports consumption. Extra credits and pay-as-you-go are separate.
struct GrokQuota: Equatable, Sendable {
    let sampledAt: Date
    let weekly: QuotaWindow
    let remaining: Double

    init?(json: String, at now: Date) {
        struct Response: Decodable {
            let status: String
            let period: String
            let usedPercent: Double
            let resetsAt: String
        }
        guard let result = try? JSONDecoder().decode(Response.self, from: Data(json.utf8)),
              result.status == "ok", result.period == "weekly", (0...100).contains(result.usedPercent) else { return nil }
        let parser = ISO8601DateFormatter()
        var reset = parser.date(from: result.resetsAt)
        if reset == nil {
            parser.formatOptions.insert(.withFractionalSeconds)
            reset = parser.date(from: result.resetsAt)
        }
        guard let reset, reset > now else { return nil }
        sampledAt = now
        remaining = 100 - result.usedPercent
        weekly = QuotaWindow(minutes: 10080, remainingPercent: Int(remaining.rounded()), resetsAt: reset)
    }

    var nextRefresh: Date {
        let periodic = sampledAt.addingTimeInterval(300)
        return min(periodic, weekly.resetsAt?.addingTimeInterval(2) ?? periodic)
    }
}

/// The official CLI returns independent pools. Never mix different models or periods.
struct AntigravityQuota: Equatable, Sendable {
    struct Group: Equatable, Sendable {
        let model: String
        let weekly: QuotaWindow?
        let hourly: QuotaWindow?
    }

    let sampledAt: Date
    let groups: [Group]

    init?(json: String, at now: Date) {
        guard let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              root["status"] as? String == "SUCCESS",
              let command = root["command"] as? [String: Any], command["name"] as? String == "usage",
              let data = command["data"] as? [String: Any],
              let rawGroups = data["groups"] as? [[String: Any]] else { return nil }

        let iso = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions.insert(.withFractionalSeconds)
        var result: [Group] = []
        for raw in rawGroups {
            guard let buckets = raw["buckets"] as? [[String: Any]] else { continue }
            let model: String
            switch raw["name"] as? String {
            case "Gemini Models": model = "Gemini"
            case "Claude and GPT models": model = "Claude/GPT"
            default: continue
            }
            func window(_ id: String, minutes: Int) -> QuotaWindow? {
                guard let bucket = buckets.first(where: { $0["window"] as? String == id }) else { return nil }
                var remaining: Int?
                if let value = bucket["remaining_fraction"] as? NSNumber,
                   CFGetTypeID(value) != CFBooleanGetTypeID(), (0...1).contains(value.doubleValue) {
                    remaining = Int((value.doubleValue * 100).rounded())
                }
                let reset = (bucket["reset_time"] as? String).flatMap { iso.date(from: $0) ?? fractional.date(from: $0) }
                guard reset != nil || remaining != nil else { return nil }
                return QuotaWindow(minutes: minutes, remainingPercent: remaining, resetsAt: reset)
            }
            let week = window("weekly", minutes: 10080)
            let hour = window("5h", minutes: 300)
            guard week != nil || hour != nil, !result.contains(where: { $0.model == model }) else { continue }
            result.append(Group(model: model, weekly: week, hourly: hour))
        }
        guard !result.isEmpty else { return nil }
        sampledAt = now
        groups = result.sorted { $0.model > $1.model } // Gemini first
    }

    var nextRefresh: Date {
        let upcoming = groups.flatMap { [$0.weekly?.resetsAt, $0.hourly?.resetsAt] }
            .compactMap { $0 }.filter { $0 > sampledAt }.min()
        let periodic = sampledAt.addingTimeInterval(300)
        return min(periodic, upcoming?.addingTimeInterval(2) ?? periodic)
    }
}

/// Quota is shared across Codex sessions. Context is local to a single task.
struct CodexQuota: Equatable, Sendable {
    let sampledAt: Date
    let plan: String?
    let hourly: QuotaWindow?
    let weekly: QuotaWindow?

    init?(_ limits: [String: Any], at timestamp: Date) {
        if let id = limits["limit_id"] as? String, id != "codex" { return nil }
        var hours: QuotaWindow?
        var week: QuotaWindow?
        for key in ["primary", "secondary"] {
            guard let entry = limits[key] as? [String: Any],
                  let minutes = entry["window_minutes"] as? Int,
                  minutes == 10080 || ((60..<1440).contains(minutes) && minutes % 60 == 0) else { continue }
            var remaining: Int?
            if let used = entry["used_percent"] as? NSNumber,
               CFGetTypeID(used) != CFBooleanGetTypeID(), (0...100).contains(used.doubleValue) {
                remaining = Int((100 - used.doubleValue).rounded())
            }
            var resets: Date?
            if let seconds = entry["resets_at"] as? NSNumber, CFGetTypeID(seconds) != CFBooleanGetTypeID(),
               seconds.doubleValue > 0, seconds.doubleValue < 100_000_000_000 {
                resets = Date(timeIntervalSince1970: seconds.doubleValue)
            }
            let window = QuotaWindow(minutes: minutes, remainingPercent: remaining, resetsAt: resets)
            if minutes == 10080 { week = window } else { hours = window }
        }
        guard hours != nil || week != nil ||
                (limits["limit_id"] as? String == "codex" && (limits["primary"] != nil || limits["secondary"] != nil))
        else { return nil }
        sampledAt = timestamp
        plan = limits["plan_type"] as? String
        hourly = hours
        weekly = week
    }
}

struct TokenUsageInfo: Equatable, Sendable {
    let contextUsedTokens: Int
    let contextWindowTokens: Int
    let lastInputTokens: Int?
    let lastCachedTokens: Int?
    let lastOutputTokens: Int?
    var sessionTotalTokens: Int? = nil

    var remainingPercent: Int {
        guard contextWindowTokens > 0 else { return 0 }
        let remaining = 1 - Double(contextUsedTokens) / Double(contextWindowTokens)
        return Int((min(1, max(0, remaining)) * 100).rounded())
    }
}

struct AITaskItem: Identifiable, Equatable, Sendable {
    let id: String
    let projectName: String
    let workingDirectory: String
    let executor: ExecutorKind
    let state: TaskRunState
    let startedAt: Date?
    let lastActiveAt: Date
    let viaMCP: Bool
    let viaAntigravity: Bool
    let accessMode: SandboxAccessMode?
    let modelName: String?
    let agentDetail: String?
    let tokenUsage: TokenUsageInfo?

    var executorName: String {
        executor == .other ? (agentDetail ?? executor.rawValue) : executor.rawValue
    }

    /// Compact secondary tag shown beneath project name when metadata exists.
    var metadataTag: String? {
        var parts: [String] = []
        if viaMCP {
            parts.append("MCP")
        } else if viaAntigravity && executor == .codex {
            parts.append("反重力调起")
        }
        if let mode = accessMode {
            parts.append(mode.shortLabel)
        }
        if let model = modelName, !model.isEmpty {
            parts.append(Self.shortModelName(model))
        }
        if executor != .other, let detail = agentDetail, !detail.isEmpty, parts.isEmpty {
            parts.append(detail)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func shortModelName(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("gpt-") {
            s.removeFirst(4)
        } else if s.hasPrefix("gemini-4-") {
            s = s.dropFirst("gemini-4-".count).split(separator: "-").map {
                $0 == "medium" ? "Med" : $0.capitalized
            }.joined(separator: " ")
        } else if s.hasPrefix("gemini-") {
            s.removeFirst(7)
        }
        if s.count > 14 {
            return String(s.prefix(14))
        }
        return s
    }

    func formattedTime(now: Date) -> String {
        switch state {
        case .running:
            let base = startedAt ?? lastActiveAt
            let elapsed = max(0, Int(now.timeIntervalSince(base)))
            return Self.formatDuration(elapsed)
        case .justFinished, .idle:
            let ago = max(0, Int(now.timeIntervalSince(lastActiveAt)))
            return Self.formatRelativeAgo(ago)
        }
    }

    static func formatDuration(_ seconds: Int) -> String {
        if seconds < 3600 {
            let m = seconds / 60
            let s = seconds % 60
            return String(format: "%02d:%02d", m, s)
        } else {
            let h = seconds / 3600
            let m = (seconds % 3600) / 60
            return String(format: "%dh%02dm", h, m)
        }
    }

    static func formatRelativeAgo(_ seconds: Int) -> String {
        if seconds < 5 {
            return "刚刚"
        } else if seconds < 60 {
            return "\(seconds)s前"
        } else if seconds < 3600 {
            return "\(seconds / 60)m前"
        } else {
            return "\(seconds / 3600)h前"
        }
    }

    var tooltipText: String {
        var lines: [String] = [
            "项目: \(projectName)",
            "执行者: \(executorName)\(viaMCP ? " (反重力 MCP 调起)" : (viaAntigravity && executor == .codex ? " (反重力子进程调起)" : ""))",
            "状态: \(state.rawValue)"
        ]
        if !workingDirectory.isEmpty {
            lines.append("目录: \(workingDirectory)")
        }
        if let model = modelName, !model.isEmpty {
            lines.append("模型: \(model)")
        }
        if let mode = accessMode {
            lines.append("权限: \(mode.detailedLabel)")
        }
        if let detail = agentDetail, !detail.isEmpty {
            lines.append("来源: \(detail)")
        }
        return lines.joined(separator: "\n")
    }
}

enum OverallBoardIndicator: Equatable, Sendable {
    case running(Int)
    case justFinished(Int)
    case idle
}

struct MonitorSnapshot: Equatable, Sendable {
    let items: [AITaskItem]
    let totalRunningCount: Int
    let totalFinishedCount: Int
    let lastActiveAt: Date?
    let sampledAt: Date

    var quota: CodexQuota? = nil
    var recognized: [String] = []
    var antigravityAvailable: Bool = false

    var grokBotState: GrokBotState = .closed
    var cloud: [CloudMonitor] = []
    var usage: [String: [ProviderWindow]] = [:]

    var grokRemote: GrokCloud? = nil

    var uncertain: Bool {
        (recognized.contains("Grok Build") && grokRemote == nil) || grokBotState.notice != nil || cloud.contains {
            !$0.enabled || $0.state == .unavailable || !$0.state.canReportUsage
        }
    }
    var providers: [String] {
        Set(recognized.filter { !Self.grokClients.contains($0) }.map {
            $0 == "Claude Code" ? "Claude" : $0
        }).sorted()
    }

    // Computed before the desktop task list is capped at eight rows.
    var runningBrands: Set<WeeklyQuota.Brand> = []

    static let grokClients: Set<String> = ["Grok","Grok Bot","Grok Build"]
    var hasGrok: Bool { !Self.grokClients.isDisjoint(with: recognized) }
    var grokApps: [String] { ["Grok Build","Grok Bot"].filter(recognized.contains) }
    var unmetered: [String] {
        providers.filter { name in usage[name] == nil && !cloud.contains { $0.brand == name } }
    }

    var indicator: OverallBoardIndicator {
        if totalRunningCount > 0 {
            return .running(totalRunningCount)
        }
        if totalFinishedCount > 0 {
            return .justFinished(totalFinishedCount)
        }
        return .idle
    }

    var hasRunningTasks: Bool {
        totalRunningCount > 0
    }
}

/// Shared by the board and the menu strip. Never substitute a shorter window for a week.
struct WeeklyQuota: Equatable, Sendable {
    enum Brand: Hashable, Sendable {
        case codex, antigravity, grok, tool(String)

        var name: String {
            switch self {
            case .codex: return "Codex"
            case .antigravity: return "反重力"
            case .grok: return "Grok"
            case .tool(let name): return name
            }
        }

        init?(running task: AITaskItem) {
            guard task.state == .running else { return nil }
            switch task.executor {
            case .codex: self = .codex
            case .antigravity: self = .antigravity
            case .other:
                guard let name = task.agentDetail, !name.isEmpty else { return nil }
                if name == "Grok" { self = .grok }
                else { self = .tool(name == "Claude Code" ? "Claude" : name) }
            }
        }
    }

    struct Value: Equatable, Sendable {
        let name: String
        let percent: Int?
        let label: String

        init(_ name: String, _ window: QuotaWindow?, sampled: Date, now: Date, precise: Double? = nil) {
            self.name = name
            guard let window, window.minutes == 10080, !window.isExpired(at: now, sampledAt: sampled),
                  let remaining = window.remainingPercent else {
                percent = nil
                label = "—"
                return
            }
            percent = remaining
            if let precise, precise > 0 && precise < 0.1 {
                label = "<0.1%"
            } else if let precise, precise < 99.95 && precise.rounded() != precise {
                label = String(format: "%.1f%%", precise)
            } else {
                label = "\(remaining)%"
            }
        }
    }
    let brand: Brand
    let values: [Value]
    var running = false
    var notice: String? = nil

    var hint: String {
        let status = running ? [brand.name + " 运行中"] : (values.first?.name == brand.name ? [] : [brand.name])
        return (status + values.map { "\($0.name) 周剩余 \($0.percent == nil ? "待更新" : $0.label)" } + [notice].compactMap { $0 }).joined(separator: "\n")
    }
}

extension MonitorSnapshot {
    func menuRows(_ weekly: [WeeklyQuota]) -> [WeeklyQuota] {
        var rows = weekly
        var extra = runningBrands
        for index in rows.indices {
            rows[index].running = extra.remove(rows[index].brand) != nil
        }
        // An executing tool without a weekly meter still needs its own activity mark.
        for brand in extra.sorted(by: { $0.name < $1.name }) {
            rows.append(WeeklyQuota(brand: brand, values: [], running: true))
        }
        return rows
    }

    func weeklySummary(at now: Date, antigravity: AntigravityQuota?, agyUnavailable: Bool,
                       grok: GrokQuota?, grokUnavailable: Bool) -> [WeeklyQuota] {
        var rows: [WeeklyQuota] = []
        if let quota, let window = quota.weekly {
            rows.append(WeeklyQuota(brand: .codex, values: [
                .init("Codex", window, sampled: quota.sampledAt, now: now)
            ]))
        }
        if antigravityAvailable {
            let values = antigravity?.groups.map { group in
                WeeklyQuota.Value("反重力 · " + group.model, agyUnavailable ? nil : group.weekly,
                                  sampled: antigravity?.sampledAt ?? now, now: now)
            } ?? [.init("反重力", nil, sampled: now, now: now)]
            rows.append(WeeklyQuota(brand: .antigravity, values: values))
        }
        if hasGrok {
            // Adjacent app marks have independent activity, with a single trailing plan balance.
            let apps = grokApps
            let brands: [WeeklyQuota.Brand] = apps.isEmpty ? [.grok] : apps.map { .tool($0) }
            let value = WeeklyQuota.Value(apps.count > 1 ? "Grok 共享" : "Grok",
                grokUnavailable ? nil : grok?.weekly, sampled: grok?.sampledAt ?? now,
                now: now, precise: grok?.remaining)
            for brand in brands {
                rows.append(WeeklyQuota(brand: brand, values: brand == brands.last ? [value] : [],
                    notice: brand.name == "Grok Bot" ? grokBotState.notice : nil))
            }
        }
        for name in providers {
            let weeks = (usage[name] ?? []).filter { $0.window.minutes == 10080 && $0.isCurrent(at: now) }
            guard !weeks.isEmpty else { continue }
            let values = weeks.map { WeeklyQuota.Value(name + " · " + $0.label, $0.window, sampled: $0.sampledAt, now: now) }
            rows.append(WeeklyQuota(brand: .tool(name), values: values))
        }
        return rows
    }
}

enum MenuStripLayout {
    static func width(for rows: [WeeklyQuota]) -> CGFloat {
        guard !rows.isEmpty else { return 84 }
        // Accommodate two separate Grok logos inside the previous four-percentage footprint.
        let width = rows.reduce(CGFloat(9)) { width, row in
            width + 23 + CGFloat(row.values.count) * 36 + (row.brand.name.hasPrefix("Grok") && !row.values.isEmpty ? 3 : 0)
        }
        return width
    }


    /// Keep the right edge clear of the camera and reserve the left side for the app menus.
    static func frame(in area: CGRect?, width: CGFloat) -> CGRect? {
        guard let area, area.height >= 28, width > 0, area.width >= 490 + width + 12 else { return nil }
        return CGRect(x: floor(area.maxX - width - 12), y: floor(area.midY - 13), width: width, height: 26)
    }
}
