import Foundation
import Darwin
import SQLite3
import Security

/// Pure read-only, low-CPU local AI activity detector.
/// Accessed exclusively on a dedicated serial background queue.
final class ProcessAndSessionDetector {

    struct ProcessEntry {
        let pid: Int32
        let ppid: Int32
        let cpu: Double
        let elapsedSeconds: TimeInterval
        let executablePath: String
        let executableName: String
        let args: String
    }

    private enum CodexTurnState: Equatable {
        case unknown
        case running
        case completed
        case waiting
    }

    private struct CodexSessionRecord {
        let filePath: String
        let sessionId: String
        var inode: UInt64
        var cwd: String
        var originator: String
        var isAuxiliary: Bool
        var isExecSource: Bool
        var isTerminal: Bool
        var sessionStartedAt: Date?
        var model: String?
        var tokenUsage: TokenUsageInfo?
        var accessMode: SandboxAccessMode?
        var turnState: CodexTurnState
        var lastTaskStartedAt: Date?
        var lastActivityAt: Date?
        var fileModifiedAt: Date
        var fileSize: UInt64
        var parsedOffset: UInt64
        var trailingPartialBytes: Data
    }

    private enum CwdLookupResult {
        case resolved(String)
        case failed
    }

    private let selfPID: Int32 = ProcessInfo.processInfo.processIdentifier
    private let currentUIDString: String = String(getuid())
    let homeDir: String
    let cloudPoller = CloudPoller(fetch: { ProcessAndSessionDetector.readGrokCloud() }, active: { $0.build + $0.bot > 0 })
    let copilotPoller = CloudPoller(fetch: { ProcessAndSessionDetector.readCopilotCloud() }, active: { $0.count > 0 })
    var copilotCloud: (Bool, Date) -> CopilotCloud? = { _,_ in nil }
    var grokCloud: (Bool, Date) -> GrokCloud? = { _,_ in nil }
    var monitorReport: ((Date) -> MonitorReport?)?
    var grokBotReader: (Int32) -> GrokBotState = { _ in .monitorOffline }
    var cloudReader: (String, Int32) -> CloudSample = { _, _ in CloudSample(state: .monitorOffline) }
    var cloudEnabled: (String) -> Bool = {
        Bundle.main.bundleIdentifier == "com.yuan.AIStatusMiniBoard" &&
            (MonitorReport.providers.contains($0) || UserDefaults.standard.bool(forKey: CloudMonitor.key($0)))
    }
    var visibleMeters: [String: (pid: Int32, windows: [ProviderWindow])] = [:]
    private var seenProviders: [String: String] = [:]
    private static let providersKey = "AIStatusMiniBoard.usedProviders"

    init(homeDir: String = FileManager.default.homeDirectoryForCurrentUser.path) {
        self.homeDir = homeDir
        if Bundle.main.bundleIdentifier == "com.yuan.AIStatusMiniBoard",
           homeDir == FileManager.default.homeDirectoryForCurrentUser.path {
            monitorReport = MonitorBridge.read(now:)
            grokCloud = cloudPoller.read(enabled:now:)
            copilotCloud = copilotPoller.read(enabled:now:)
            seenProviders = UserDefaults.standard.dictionary(forKey: Self.providersKey) as? [String: String] ?? [:]
        }
    }

    private let codexActiveWindowSeconds: TimeInterval = 90
    private let maxCacheEntries: Int = 32
    private static let pipeReadQueue = DispatchQueue(label: "com.yuan.aistatus.piperead", qos: .utility, attributes: .concurrent)

    // Bounded caches (pruned by both TTL and hard count cap).
    private var latestQuota: CodexQuota?
    private var restoringQuota = true
    private var codexSessionCache: [String: CodexSessionRecord] = [:]
    private var transcriptCache: [String: TranscriptSummary] = [:]
    private var previousStarts: [String: Date] = [:]
    private var lsofNegativeCache: [String: Date] = [:]
    private var lastValidAntigravityRows: [AntigravityRow] = []
    private var lastValidAntigravitySampledAt: Date?
    private var lastObservedActiveAt: Date?
    private var processScanFailedAt: Date?

    private static let otherAgents: [(binary: String, package: String?, label: String)] = [
        ("claude", "@anthropic-ai/claude-code", "Claude Code"),
        ("grok", "@xai-official/grok", "Grok"),
        ("grok-cli", nil, "Grok"),
        ("workbuddy", nil, "WorkBuddy"),
        ("codebuddy", "@tencent-ai/codebuddy-code", "WorkBuddy"),
        ("cbc", nil, "WorkBuddy"),
        ("copilot", "@github/copilot", "GitHub Copilot"),
        ("gemini", "@google/gemini-cli", "Gemini CLI"),
        ("kimi", nil, "Kimi CLI"),
        ("aider", nil, "Aider"),
        ("goose", nil, "Goose"),
        ("opencode", "opencode-ai", "OpenCode"),
        ("cursor-agent", nil, "Cursor Agent"),
        ("cline", nil, "Cline"),
        ("qwen", "@qwen-code/qwen-code", "Qwen CLI")
    ]

    private static let candidateExecutableNames: Set<String> = Set(otherAgents.map(\.binary)).union([
        "codex", "agy", "language_server", "node", "bun", "python", "python3"
    ])

    func poll(now: Date = Date()) -> MonitorSnapshot? {
        return autoreleasepool {
            performPoll(now: now)
        }
    }

    private func performPoll(now: Date) -> MonitorSnapshot? {
        guard let processes = snapshotProcesses() else {
            // Suppress one-off polling errors, but never freeze an old green row indefinitely.
            let since = processScanFailedAt ?? now
            processScanFailedAt = since
            guard now.timeIntervalSince(since) >= 6 else { return nil }
            return MonitorSnapshot(items: [], totalRunningCount: 0, totalFinishedCount: 0,
                                   lastActiveAt: lastObservedActiveAt, sampledAt: now,
                                   quota: installedCLI("codex") || isInstalledApp("Codex") || isInstalledApp("ChatGPT") ? latestQuota : nil,
                                   antigravityAvailable: Self.canQueryAntigravity(homeDir: homeDir))
        }
        processScanFailedAt = nil
        return detect(processes: processes, now: now)
    }

    func detect(processes allProcesses: [ProcessEntry], now: Date) -> MonitorSnapshot {
        pruneCaches(now: now)
        // Quota probes must not attach old CLI summaries or start helper tasks.
        var excluded: Set<Int32> = [selfPID]
        for p in allProcesses where ["agy", "grok", "grok-cli"].contains(p.executableName) {
            let args = Self.normalizedTokensWithoutArgv0(fromArgs: p.args, executablePath: p.executablePath)
            if args.first == "usage" || (p.executableName != "agy" && args.starts(with: ["cloud","list"])) {
                excluded.insert(p.pid)
            }
        }
        var previousCount: Int
        repeat {
            previousCount = excluded.count
            for p in allProcesses where excluded.contains(p.ppid) { excluded.insert(p.pid) }
        } while previousCount < excluded.count
        let processes = allProcesses.filter { !excluded.contains($0.pid) }
        var byPID: [Int32: ProcessEntry] = [:]
        byPID.reserveCapacity(processes.count)
        for p in processes { byPID[p.pid] = p }

        // 1. Identify anchor server/daemon PIDs
        var antigravityServerPIDs = Set<Int32>()
        var codexMCPServerPIDs = Set<Int32>()
        var desktopStartedAt: Date?
        var agyStartedAt: Date?

        for p in processes where p.pid != selfPID {
            if Self.isNoiseProcess(p) { continue }
            if Self.isAntigravityLanguageServer(p) {
                antigravityServerPIDs.insert(p.pid)
            } else if p.executableName == "agy" && !p.args.isEmpty {
                let args = Self.normalizedTokensWithoutArgv0(fromArgs: p.args, executablePath: p.executablePath)
                if !Self.hasServiceFlags(args) {
                    let start = now.addingTimeInterval(-p.elapsedSeconds)
                    agyStartedAt = min(agyStartedAt ?? start, start)
                }
            } else if p.args.contains("codex-mcp-server") {
                codexMCPServerPIDs.insert(p.pid)
            } else if Self.isCodexDesktopDaemon(p), Self.codexSubcommand(p) == "app-server" {
                let start = now.addingTimeInterval(-p.elapsedSeconds)
                desktopStartedAt = min(desktopStartedAt ?? start, start)
            }
        }

        // A service's direct child can corroborate an existing turn, never create a row.
        var activeTools: [AntigravityTool] = []
        for child in processes where antigravityServerPIDs.contains(child.ppid) {
            guard child.pid != selfPID, !codexMCPServerPIDs.contains(child.pid),
                  !Self.isNoiseProcess(child), !Self.isCodexDesktopDaemon(child),
                  !Self.isCodexCLIProcess(child), !child.args.contains("sidecar_sdk"),
                  !child.args.contains("mcp-server"), !child.args.contains("mcp-entry"),
                  !child.executablePath.contains("Antigravity Helper"),
                  !Self.hasServiceFlags(Self.normalizedTokensWithoutArgv0(fromArgs: child.args, executablePath: child.executablePath))
            else { continue }
            var cwd = ""
            if case .resolved(let path) = resolveProcessCwd(pid: child.pid), !Self.isTrivialRootPath(path) {
                cwd = Self.normalizePath(path)
            }
            activeTools.append(AntigravityTool(cwd: cwd, args: child.args))
        }

        // 2. Scan recent ~/.codex/sessions/ incrementally via openat(O_NOFOLLOW | O_DIRECTORY) + O_NONBLOCK
        let recentCodexSessions = scanRecentCodexSessions(now: now) ?? []

        // 3. A CLI can represent a one-shot job or a terminal with a live turn.
        struct CandidateProcess {
            let entry: ProcessEntry
            let executor: ExecutorKind
            let viaMCP: Bool
            let viaAG: Bool
            let detail: String?
        }

        let agyItems = agyStartedAt.flatMap { start in
            queryAntigravityConversations(now: now, activeTools: [], cli: true).filter {
                $0.lastActiveAt >= start.addingTimeInterval(-2)
            }
        } ?? []
        var rawCandidates: [CandidateProcess] = []
        for p in processes where p.pid != selfPID {
            if p.args.isEmpty { continue }
            if Self.isNoiseProcess(p) { continue }
            if antigravityServerPIDs.contains(p.pid) || codexMCPServerPIDs.contains(p.pid) { continue }
            if Self.isCodexDesktopDaemon(p) { continue }

            if Self.isCodexCLIProcess(p) {
                let ancestry = inspectAncestry(
                    pid: p.pid,
                    byPID: byPID,
                    codexMCPPIDs: codexMCPServerPIDs,
                    antigravityPIDs: antigravityServerPIDs
                )
                rawCandidates.append(CandidateProcess(
                    entry: p,
                    executor: .codex,
                    viaMCP: ancestry.viaMCP,
                    viaAG: ancestry.viaAntigravity,
                    detail: nil
                ))
            } else if agyItems.isEmpty && Self.isAgyCLIProcess(p) {
                rawCandidates.append(CandidateProcess(
                    entry: p,
                    executor: .antigravity,
                    viaMCP: false,
                    viaAG: false,
                    detail: "agy CLI"
                ))
            } else if let otherAgentName = Self.detectOtherAIAgent(p) {
                rawCandidates.append(CandidateProcess(
                    entry: p,
                    executor: .other,
                    viaMCP: false,
                    viaAG: false,
                    detail: otherAgentName
                ))
            }
        }

        // Fold wrapper processes (e.g. `node .../bin/codex` spawning vendor `codex` binary)
        let candidateByPID = Dictionary(uniqueKeysWithValues: rawCandidates.map { ($0.entry.pid, $0) })
        let deduplicatedCandidates = rawCandidates.filter { cand in
            var cur = cand.entry.ppid
            var seen = Set<Int32>()
            for _ in 0..<6 {
                guard cur > 1, seen.insert(cur).inserted else { break }
                if let parentCand = candidateByPID[cur], parentCand.executor == cand.executor,
                   cand.executor != .other || parentCand.detail == cand.detail {
                    return false
                }
                guard let parentEntry = byPID[cur] else { break }
                cur = parentEntry.ppid
            }
            return true
        }

        // Resolve working directories
        var resolvedCwds: [Int32: String] = [:]
        var pidsNeedingLsof: [(pid: Int32, negKey: String)] = []

        for cand in deduplicatedCandidates {
            let pid = cand.entry.pid
            if let flagDir = Self.extractDirectoryFromArgs(cand.entry.args, executablePath: cand.entry.executablePath),
               !Self.isTrivialRootPath(flagDir) {
                resolvedCwds[pid] = Self.normalizePath(flagDir)
                continue
            }
            switch resolveProcessCwd(pid: pid) {
            case .resolved(let path):
                if !Self.isTrivialRootPath(path) {
                    resolvedCwds[pid] = Self.normalizePath(path)
                }
            case .failed:
                let approxStart = Int((now.timeIntervalSince1970 - cand.entry.elapsedSeconds) / 10.0)
                let negKey = "\(pid):\(approxStart)"
                if let failedAt = lsofNegativeCache[negKey], now.timeIntervalSince(failedAt) < 30 {
                    continue
                }
                pidsNeedingLsof.append((pid, negKey))
            }
        }

        if !pidsNeedingLsof.isEmpty {
            let lsofMap = resolveCwdsViaLsof(pids: pidsNeedingLsof.map(\.pid))
            for entry in pidsNeedingLsof {
                if let path = lsofMap[entry.pid], !Self.isTrivialRootPath(path) {
                    resolvedCwds[entry.pid] = Self.normalizePath(path)
                } else {
                    lsofNegativeCache[entry.negKey] = now
                }
            }
        }

        var activeItemsByKey: [String: AITaskItem] = [:]
        var claimedCodexSessionIds = Set<String>()

        for cand in deduplicatedCandidates {
            let p = cand.entry
            let cwd = resolvedCwds[p.pid] ?? ""
            let procApproxStart = Date(timeIntervalSince1970: (now.timeIntervalSince1970 - max(0, p.elapsedSeconds)).rounded())
            let cliMeta: (model: String?, accessMode: SandboxAccessMode?) = (cand.executor == .codex)
                ? Self.extractCodexFlagsBeforePrompt(fromArgs: p.args, executablePath: p.executablePath)
                : (nil, nil)

            let matchedSession: CodexSessionRecord? = (cand.executor == .codex)
                ? matchActiveCodexSession(
                    forCwd: cwd,
                    processStartedAt: procApproxStart,
                    sessions: recentCodexSessions,
                    excluding: claimedCodexSessionIds
                )
                : nil
            if let sid = matchedSession?.sessionId {
                claimedCodexSessionIds.insert(sid)
            }

            // A long-lived terminal is not work. Only a live turn or an explicit one-shot
            // invocation counts. Desktop sessions never bind to a same-directory CLI.
            if cand.executor == .codex {
                if let session = matchedSession {
                    guard !session.isAuxiliary, session.turnState == .running,
                          Self.codexOneShot(p) || isRecent(session, now: now) else { continue }
                } else if !Self.codexOneShot(p) || cwd.isEmpty {
                    continue
                }
            }

            let effectiveCwd = !cwd.isEmpty ? cwd : (matchedSession?.cwd ?? "")
            let projectName = deriveProjectName(fromPath: effectiveCwd, fallbackTitle: cand.detail ?? cand.executor.rawValue)

            // Prefer trusted structured session metadata over CLI arg parsing
            let model = matchedSession?.model ?? cliMeta.model
            let accessMode = matchedSession?.accessMode ?? cliMeta.accessMode

            let uniqueKey: String
            if let sid = matchedSession?.sessionId {
                uniqueKey = "codex-session|\(sid)"
            } else {
                uniqueKey = "proc|\(cand.executor.rawValue)|\(p.pid)"
            }

            let stableStartedAt: Date
            if let prevStart = previousStarts[uniqueKey],
               abs(prevStart.timeIntervalSince(procApproxStart)) <= 5.0 {
                stableStartedAt = prevStart
            } else {
                stableStartedAt = procApproxStart
            }

            activeItemsByKey[uniqueKey] = AITaskItem(
                id: uniqueKey,
                projectName: projectName,
                workingDirectory: effectiveCwd,
                executor: cand.executor,
                state: .running,
                startedAt: matchedSession?.lastTaskStartedAt ?? stableStartedAt,
                lastActiveAt: matchedSession?.lastActivityAt ?? stableStartedAt,
                viaMCP: cand.viaMCP,
                viaAntigravity: cand.viaAG,
                accessMode: accessMode,
                modelName: model,
                agentDetail: cand.detail,
                tokenUsage: matchedSession?.tokenUsage
            )
        }

        // Live service processes are anchors only. Never infer task activity from
        // aggregate CPU, unrelated children, or a previously completed snapshot.
        for item in agyItems { activeItemsByKey[item.id] = item }
        if !antigravityServerPIDs.isEmpty {
            for item in queryAntigravityConversations(now: now, activeTools: activeTools) {
                activeItemsByKey[item.id] = item
            }
        } else {
            lastValidAntigravityRows.removeAll()
            lastValidAntigravitySampledAt = nil
        }

        if let hostStart = desktopStartedAt {
            for session in recentCodexSessions where !session.isAuxiliary && !session.isExecSource && !session.isTerminal {
                guard session.sessionStartedAt != nil, !claimedCodexSessionIds.contains(session.sessionId),
                      session.turnState == .running, isRecent(session, now: now),
                      let last = session.lastActivityAt, last >= hostStart.addingTimeInterval(-2) else { continue }
                let key = "codex-session|\(session.sessionId)"
                let cwd = Self.normalizePath(session.cwd)
                activeItemsByKey[key] = AITaskItem(
                    id: key, projectName: deriveProjectName(fromPath: cwd, fallbackTitle: "Codex 会话"),
                    workingDirectory: cwd, executor: .codex, state: .running,
                    startedAt: min(session.lastTaskStartedAt ?? session.sessionStartedAt ?? last, now),
                    lastActiveAt: min(now, last), viaMCP: false, viaAntigravity: false,
                    accessMode: session.accessMode, modelName: session.model,
                    agentDetail: session.originator.isEmpty ? nil : session.originator,
                    tokenUsage: session.tokenUsage
                )
            }
        }

        // Discovery and running tasks are separate. Only retain a previously used tool
        // while its executable still exists, including when the app has since quit.
        let liveCLI = Set(activeItemsByKey.values.filter { $0.executor == .other }.compactMap(\.agentDetail))
        let priorProviders = seenProviders
        seenProviders = seenProviders.filter { FileManager.default.isExecutableFile(atPath: $0.value) }
        for cand in deduplicatedCandidates where cand.executor == .other {
            guard let label = cand.detail else { continue }
            let entry = cand.entry
            let path = entry.executableName == "node" || entry.executableName == "bun" || entry.executableName.hasPrefix("python")
                ? Self.launcherScript(entry) : entry.executablePath
            if let path, path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) {
                seenProviders[label] = path
            }
        }
        if let monitorReport {
            let sample = monitorReport(now)
            grokBotReader = { pid in sample?.sample(for: "Grok Bot", pid: pid).state ?? .monitorOffline }
            cloudReader = { name, pid in sample?.sample(for: name, pid: pid) ?? CloudSample(state: .monitorOffline) }
        }
        let desktop = desktopAgents(processes: processes, now: now, liveCLI: liveCLI, liveItems: Array(activeItemsByKey.values), previous: previousStarts)
        for (label, path) in desktop.installed { seenProviders[label] = path }
        for item in desktop.items { activeItemsByKey[item.id] = item }
        if seenProviders != priorProviders, Bundle.main.bundleIdentifier == "com.yuan.AIStatusMiniBoard",
           homeDir == FileManager.default.homeDirectoryForCurrentUser.path {
            UserDefaults.standard.set(seenProviders, forKey: Self.providersKey)
        }
        let known = Set(seenProviders.keys).union(liveCLI)
        // A recent usage export also proves past use, but only if the client is still installed.
        var eligible = known
        for agent in Self.otherAgents where !eligible.contains(agent.label) && installedCLI(agent.binary) {
            eligible.insert(agent.label)
        }
        for (app, label) in [("Claude","Claude"),("Cursor","Cursor Agent"),("Kimi","Kimi CLI"),("OpenCode","OpenCode")] {
            if isInstalledApp(app) { eligible.insert(label) }
        }
        let usage = desktop.usage.merging(providerFeeds(for: eligible, now: now)) { current, _ in current }
        let recognized = known.union(usage.keys).sorted()
        var monitors = desktop.cloud
        let hasCopilot = recognized.contains(CopilotCloud.name)
        let enabled = hasCopilot && cloudEnabled(CopilotCloud.name)
        let copilot = copilotCloud(enabled, now)
        if hasCopilot {
            let state = copilot.map { $0.count > 0 ? GrokBotState.working($0.count) : .idle } ?? .unavailable
            monitors.append(CloudMonitor(name: CopilotCloud.name, pid: 0, enabled: enabled, state: state))
        }
        let remote = grokCloud(recognized.contains("Grok Build") || recognized.contains("Grok Bot"), now)
        let counts = [("Grok Build",remote?.build),("Grok Bot",remote?.bot),(CopilotCloud.name,copilot?.count)]
        for (name, rawCount) in counts where recognized.contains(name) {
            guard let count = rawCount, count > 0 else { continue }
            // Local Build turns run separately. Bot and Copilot can mirror the cloud roster.
            let mirrored = name == "Grok Build" ? 0 : activeItemsByKey.values.filter { $0.executorName == name }.count
            guard count > mirrored else { continue }
            for index in mirrored..<count {
                let key = "cloud|\(name)|\(index)"
                activeItemsByKey[key] = AITaskItem(
                    id: key, projectName: count == 1 ? "云端任务" : "云端任务 \(index + 1)",
                    workingDirectory: "", executor: .other, state: .running,
                    startedAt: previousStarts[key] ?? now, lastActiveAt: now, viaMCP: false,
                    viaAntigravity: false, accessMode: nil, modelName: nil, agentDetail: name, tokenUsage: nil)
            }
        }
        let codexAvailable = desktopStartedAt != nil || rawCandidates.contains { $0.executor == .codex } ||
            installedCLI("codex") || isInstalledApp("Codex") || isInstalledApp("ChatGPT")
        previousStarts = activeItemsByKey.compactMapValues(\.startedAt)
        if !activeItemsByKey.isEmpty { lastObservedActiveAt = now }
        let combined = activeItemsByKey.values.sorted { lhs, rhs in
            if lhs.executor.sortPriority != rhs.executor.sortPriority {
                return lhs.executor.sortPriority < rhs.executor.sortPriority
            }
            let lStart = lhs.startedAt ?? lhs.lastActiveAt
            let rStart = rhs.startedAt ?? rhs.lastActiveAt
            if lStart != rStart { return lStart > rStart }
            if lhs.projectName != rhs.projectName {
                return lhs.projectName.localizedStandardCompare(rhs.projectName) == .orderedAscending
            }
            return lhs.id < rhs.id
        }
        let runningBrands = Set(combined.compactMap(WeeklyQuota.Brand.init(running:)))
        let displayItems = combined.count > 8 ? Array(combined.prefix(8)) : combined

        return MonitorSnapshot(
            items: displayItems,
            totalRunningCount: combined.count,
            totalFinishedCount: 0,
            lastActiveAt: lastObservedActiveAt,
            sampledAt: now,
            quota: codexAvailable ? latestQuota : nil,
            recognized: recognized,
            antigravityAvailable: Self.canQueryAntigravity(homeDir: homeDir),
            grokBotState: desktop.grokBotState,
            cloud: monitors,
            usage: usage,
            grokRemote: remote,
            runningBrands: runningBrands
        )
    }

    private func pruneCaches(now: Date) {
        lsofNegativeCache = Self.pruneAndCap(
            lsofNegativeCache,
            maxCount: 64,
            keep: { now.timeIntervalSince($0) <= 30 },
            dateOf: { $0 }
        )
        codexSessionCache = Self.pruneAndCap(
            codexSessionCache,
            maxCount: maxCacheEntries,
            keep: { now.timeIntervalSince(min($0.fileModifiedAt, now)) <= 900 },
            dateOf: \.fileModifiedAt
        )
    }

    private static func pruneAndCap<V>(
        _ dict: [String: V],
        maxCount: Int,
        keep: (V) -> Bool,
        dateOf: (V) -> Date
    ) -> [String: V] {
        let filtered = dict.filter { keep($0.value) }
        guard filtered.count > maxCount else { return filtered }
        let topPairs = filtered.sorted { dateOf($0.value) > dateOf($1.value) }.prefix(maxCount)
        return Dictionary(uniqueKeysWithValues: topPairs.map { ($0.key, $0.value) })
    }

    // MARK: - Two-Stage Minimal Process Snapshot (Avoids Reading Unrelated Process Args)

    private func snapshotProcesses() -> [ProcessEntry]? {
        // Stage 1: Lightweight process table WITHOUT `args=` (avoids reading unrelated process CLI tokens into memory)
        guard let stage1 = Self.runSubprocess(
            executable: "/bin/ps",
            arguments: ["-U", currentUIDString, "-o", "pid=,ppid=,pcpu=,etime=,comm="],
            timeout: 1.0
        ) else {
            return nil
        }

        struct BasicProc {
            let pid: Int32
            let ppid: Int32
            let cpu: Double
            let elapsed: TimeInterval
            let comm: String
        }

        var basics: [BasicProc] = []
        basics.reserveCapacity(160)

        stage1.enumerateLines { rawLine, _ in
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { return }

            var scanner = SubstringScanner(line)
            guard let pidStr = scanner.nextToken(), let pid = Int32(pidStr),
                  let ppidStr = scanner.nextToken(), let ppid = Int32(ppidStr),
                  let cpuStr = scanner.nextToken(),
                  let etimeStr = scanner.nextToken() else {
                return
            }
            let commRest = scanner.remainingTrimmed()
            guard !commRest.isEmpty else { return }

            let cpu = Double(cpuStr.replacingOccurrences(of: ",", with: ".")) ?? 0
            let elapsed = Self.parsePsElapsedTime(String(etimeStr))
            basics.append(BasicProc(pid: pid, ppid: ppid, cpu: cpu, elapsed: elapsed, comm: String(commRest)))
        }

        guard !basics.isEmpty else { return nil }

        // Resolve `proc_pidpath` and fetch `args=` ONLY for candidate AI executables (typically ~5-15 PIDs)
        var execInfoByPID: [Int32: (path: String, name: String)] = [:]
        var candidatePIDsForArgs: [Int32] = []

        for b in basics where b.pid != selfPID {
            let commBase = (b.comm as NSString).lastPathComponent.lowercased()
            let mightBeCandidate =
                Self.candidateExecutableNames.contains(commBase) ||
                commBase.hasPrefix("python") ||
                commBase.hasPrefix("codex") ||
                commBase.hasPrefix("language_") ||
                commBase.hasPrefix("antigrav") ||
                commBase.hasPrefix("claude") ||
                commBase.hasPrefix("gemini") ||
                commBase.hasPrefix("cursor") ||
                b.comm.contains("/usr/local/bin/n") || // truncated `/usr/local/bin/node` in 16-char macOS `comm`
                b.comm.contains("/opt/homebrew/") ||
                b.comm.contains("/.local/") ||
                b.comm.contains("Antigravity.app") ||
                b.comm.contains("ChatGPT.app")

            guard mightBeCandidate else { continue }

            let fullPath = Self.resolveExecutablePath(pid: b.pid) ?? b.comm
            let exeName = (fullPath as NSString).lastPathComponent
            let exeLower = exeName.lowercased()

            if Self.candidateExecutableNames.contains(exeLower) || exeLower.hasPrefix("python") {
                execInfoByPID[b.pid] = (fullPath, exeName)
                candidatePIDsForArgs.append(b.pid)
            }
        }

        // Shell tools can identify the conversation only in their arguments.
        let serverPIDs = Set(execInfoByPID.compactMap { $0.value.name == "language_server" ? $0.key : nil })
        for b in basics where serverPIDs.contains(b.ppid) && b.pid != selfPID && execInfoByPID[b.pid] == nil {
            candidatePIDsForArgs.append(b.pid)
        }

        var argsByPID: [Int32: String] = [:]
        if !candidatePIDsForArgs.isEmpty {
            let pidList = candidatePIDsForArgs.map(String.init).joined(separator: ",")
            if let stage2 = Self.runSubprocess(
                executable: "/bin/ps",
                arguments: ["-p", pidList, "-o", "pid=,args="],
                timeout: 0.9
            ) {
                stage2.enumerateLines { rawLine, _ in
                    let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                    if trimmed.isEmpty { return }
                    var scanner = SubstringScanner(trimmed)
                    guard let pidTok = scanner.nextToken(), let pid = Int32(pidTok) else { return }
                    let argsStr = String(scanner.remainingTrimmed())
                    if !argsStr.isEmpty {
                        argsByPID[pid] = argsStr
                    }
                }
                // Check if any still-alive candidate PID was missing from stage2 output
                for pid in candidatePIDsForArgs where argsByPID[pid] == nil {
                    errno = 0
                    if Darwin.kill(pid, 0) == 0 || errno == EPERM {
                        return nil
                    }
                }
            } else {
                // If any candidate PID is still alive (`kill(pid, 0) == 0` or `EPERM`), Stage-2 `ps` failed transiently: abort snapshot so running tasks aren't dropped!
                let anyStillAlive = candidatePIDsForArgs.contains { pid in
                    errno = 0
                    return Darwin.kill(pid, 0) == 0 || errno == EPERM
                }
                if anyStillAlive {
                    return nil
                }
            }
        }

        var entries: [ProcessEntry] = []
        entries.reserveCapacity(basics.count)
        for b in basics {
            let info = execInfoByPID[b.pid]
            let exePath = info?.path ?? b.comm
            let exeName = info?.name ?? (b.comm as NSString).lastPathComponent
            let args = argsByPID[b.pid] ?? ""
            entries.append(ProcessEntry(
                pid: b.pid,
                ppid: b.ppid,
                cpu: b.cpu,
                elapsedSeconds: b.elapsed,
                executablePath: exePath,
                executableName: exeName,
                args: args
            ))
        }
        return entries
    }

    private static func resolveExecutablePath(pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let ret = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard ret > 0 else { return nil }
        let len = strnlen(buffer, buffer.count)
        guard len > 0 else { return nil }
        let bytes = buffer.prefix(len).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func inspectAncestry(
        pid: Int32,
        byPID: [Int32: ProcessEntry],
        codexMCPPIDs: Set<Int32>,
        antigravityPIDs: Set<Int32>
    ) -> (viaMCP: Bool, viaAntigravity: Bool) {
        var currentPID = pid
        var visited = Set<Int32>()
        var viaMCP = false
        var viaAG = false

        for _ in 0..<12 {
            guard let entry = byPID[currentPID], entry.ppid > 1 else { break }
            let parentPID = entry.ppid
            if !visited.insert(parentPID).inserted { break }
            if codexMCPPIDs.contains(parentPID) {
                viaMCP = true
            }
            if antigravityPIDs.contains(parentPID) {
                viaAG = true
            }
            if let parent = byPID[parentPID] {
                if parent.args.contains("codex-mcp-server") {
                    viaMCP = true
                }
                if Self.isAgyCLIProcess(parent) || Self.isAntigravityLanguageServer(parent) {
                    viaAG = true
                }
            }
            currentPID = parentPID
        }
        return (viaMCP, viaAG)
    }

    private static func isNoiseProcess(_ p: ProcessEntry) -> Bool {
        let path = p.executablePath
        let args = p.args
        if args.contains("--type=renderer") ||
           args.contains("--type=gpu-process") ||
           args.contains("--type=utility") ||
           path.contains("crashpad_handler") ||
           path.contains("Aperitif Renderer") ||
           path.contains("Helper (Renderer)") ||
           path.contains("Helper (GPU)") ||
           path.contains("Helper (Plugin)") ||
           path.contains("SkyComputerUse") ||
           path.contains("ChatGPT for Chrome") ||
           path.contains("orca-menu-bar") ||
           path.contains("orca-sidecar") ||
           path.contains("Orca Agents") ||
           p.executableName == "AIStatusMiniBoard" {
            return true
        }
        return false
    }

    private static func isAntigravityLanguageServer(_ p: ProcessEntry) -> Bool {
        if p.executablePath.contains("Antigravity.app/Contents/Resources/bin/language_server") {
            return true
        }
        if p.executableName == "language_server" && p.args.contains("--override_ide_name antigravity") {
            return true
        }
        return false
    }

    private static func codexSubcommand(_ p: ProcessEntry) -> String? {
        extractFirstCodexSubcommand(fromArgs: p.args, executablePath: p.executablePath)
    }

    private static func isCodexDesktopDaemon(_ p: ProcessEntry) -> Bool {
        guard p.executableName == "codex", let sub = codexSubcommand(p) else { return false }
        return ["app-server", "exec-server", "mcp-server", "sandbox"].contains(sub)
    }

    private static func codexOneShot(_ p: ProcessEntry) -> Bool {
        guard let command = codexSubcommand(p) else { return false }
        return ["exec", "e", "review"].contains(command)
    }

    private static func isCodexCLIProcess(_ p: ProcessEntry) -> Bool {
        let direct = p.executableName == "codex"
        if !direct {
            guard ["node", "bun"].contains(p.executableName),
                  let script = launcherScript(p), ["codex", "codex.js"].contains((script as NSString).lastPathComponent),
                  !p.args.contains("codex-mcp-server") else { return false }
        }
        if let sub = codexSubcommand(p), !["exec", "e", "review", "resume", "fork"].contains(sub) { return false }
        let options = normalizedTokensWithoutArgv0(fromArgs: p.args, executablePath: p.executablePath)
        return !options.contains(where: { ["--version", "--help", "-h", "-V"].contains($0) })
    }

    private static func launcherScript(_ p: ProcessEntry) -> String? {
        // Inspect the executable script, not paths or examples in a prompt.
        let tokens = tokenizeCommandArgs(p.args)
        return tokens.dropFirst().first { !$0.hasPrefix("-") }
    }

    private static func isAgyCLIProcess(_ p: ProcessEntry) -> Bool {
        guard p.executableName == "agy" else { return false }
        let args = normalizedTokensWithoutArgv0(fromArgs: p.args, executablePath: p.executablePath)
        guard !hasServiceFlags(args) else { return false }
        // Interactive and stream-json hosts can wait indefinitely between requests.
        return args.contains("-p") || args.contains("--print") || args.contains("--prompt")
    }

    private static func hasServiceFlags(_ args: [String]) -> Bool {
        let blocked: Set<String> = ["worker", "daemon", "serve", "server", "mcp", "mcp-server", "login", "logout",
            "auth", "status", "completion", "--worker-dir", "--worker-api-socket", "--worker", "--daemon",
            "--server", "--version", "--help", "-h", "-V"]
        if args.contains(where: { $0 == "--worker" || $0.hasPrefix("--worker-") || $0 == "--daemon" }) {
            return true
        }
        return args.prefix { !["--print", "--prompt", "-p", "--message", "--task", "--"].contains($0) }
            .contains { blocked.contains(String($0.prefix(while: { $0 != "=" }))) }
    }

    private static func detectOtherAIAgent(_ p: ProcessEntry) -> String? {
        if p.executablePath.contains(".app/Contents/MacOS/") || p.executablePath.contains(".app/Contents/Frameworks/") {
            return nil
        }
        let exeLower = p.executableName.lowercased()
        let wrapped = ["node", "bun"].contains(exeLower) || exeLower.hasPrefix("python")
        let script = wrapped ? launcherScript(p) : nil
        guard let agent = otherAgents.first(where: { entry in
            if exeLower == entry.binary { return true }
            guard let path = script else { return false }
            let file = (path as NSString).lastPathComponent
            if path.hasSuffix("/bin/" + entry.binary) || path.hasSuffix("/bin/" + entry.binary + ".js") { return true }
            guard let package = entry.package else { return false }
            return path.contains("/node_modules/" + package + "/") &&
                [entry.binary, entry.binary + ".js", "cli.js", "index.js"].contains(file)
        }) else { return nil }
        var args = normalizedTokensWithoutArgv0(fromArgs: p.args, executablePath: p.executablePath)
        if let script, let index = args.firstIndex(of: script) { args.removeFirst(index + 1) }
        guard !hasServiceFlags(args), !args.contains("--input-format"), !args.contains("--input-format=stream-json"),
              !args.contains("--sdk-url"), !args.contains("--acp"), !args.contains("--stdio") else { return nil }
        let commands = ["usage", "models", "version", "update", "plugins", "config", "doctor", "install",
                        "login", "logout", "help", "acp", "mcp", "status", "auth", "ls", "list", "web", "api"]
        if let first = args.first, commands.contains(first) { return nil }
        let actions = ["--print", "--prompt", "-p", "--message", "--message-file", "--task"]
        let action = args.enumerated().contains { i, value in
            if actions.contains(value) {
                return i+1 < args.count && !args[i+1].isEmpty && !args[i+1].hasPrefix("--")
            }
            return ["--prompt=", "--message=", "--print="].contains { value.hasPrefix($0) && value.count > $0.count }
        }
        let run = ["goose", "opencode"].contains(agent.binary) && args.first == "run" && args.count > 1
        return action || run ? agent.label : nil
    }

    // A waiting interactive process needs an exact session or working-directory match.
    func interactiveMatch(_ p: ProcessEntry, file: String, directory: String) -> Bool {
        guard !Self.isNoiseProcess(p), !p.args.isEmpty else { return false }
        let args = Self.normalizedTokensWithoutArgv0(fromArgs: p.args, executablePath: p.executablePath)
        guard !Self.hasServiceFlags(args), !args.contains("--sdk-url"),
              !args.contains("--input-format"), !args.contains("--input-format=stream-json"),
              !["usage", "models", "doctor", "config", "version", "update", "help", "install"].contains(args.first ?? "") else { return false }
        for (index, arg) in args.enumerated() where arg == "--session-id" || arg == "--resume" {
            if index+1 < args.count { return args[index+1] == (file as NSString).deletingPathExtension }
        }
        guard !directory.isEmpty && !Self.isTrivialRootPath(directory) else { return false }
        if let cwd = Self.extractDirectoryFromArgs(p.args, executablePath: p.executablePath) {
            return Self.normalizePath(cwd) == Self.normalizePath(directory)
        }
        if case .resolved(let cwd) = resolveProcessCwd(pid: p.pid) {
            return Self.normalizePath(cwd) == Self.normalizePath(directory)
        }
        return false
    }

    // MARK: - Working Directory & Strict Pre-Prompt Option Parsing

    private func resolveProcessCwd(pid: Int32) -> CwdLookupResult {
        var vnodeInfo = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        let ret = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vnodeInfo, size)
        guard ret == size else { return .failed }

        let pathOpt = withUnsafePointer(to: vnodeInfo.pvi_cdir.vip_path) { tuplePtr -> String? in
            let charPtr = UnsafeRawPointer(tuplePtr).assumingMemoryBound(to: CChar.self)
            let len = strnlen(charPtr, Int(MAXPATHLEN))
            guard len > 0 else { return nil }
            let data = Data(bytes: charPtr, count: len)
            return String(decoding: data, as: UTF8.self)
        }
        guard let path = pathOpt, !path.isEmpty else { return .failed }
        return .resolved(path)
    }

    private func resolveCwdsViaLsof(pids: [Int32]) -> [Int32: String] {
        let uniquePIDs = Array(Set(pids))
        guard !uniquePIDs.isEmpty else { return [:] }
        let pidArg = uniquePIDs.map(String.init).joined(separator: ",")
        guard let out = Self.runSubprocess(
            executable: "/usr/sbin/lsof",
            arguments: ["-a", "-d", "cwd", "-Fn", "-p", pidArg],
            timeout: 0.9
        ) else {
            return [:]
        }

        var map: [Int32: String] = [:]
        var currentPID: Int32?
        out.enumerateLines { line, _ in
            if line.hasPrefix("p"), let pid = Int32(line.dropFirst()) {
                currentPID = pid
            } else if line.hasPrefix("n"), let pid = currentPID {
                let path = String(line.dropFirst())
                if !path.isEmpty {
                    map[pid] = path
                }
            }
        }
        return map
    }

    private static func normalizedTokensWithoutArgv0(fromArgs args: String, executablePath: String) -> [String] {
        if !executablePath.isEmpty && args.hasPrefix(executablePath) {
            let tail = String(args.dropFirst(executablePath.count))
            var toks = tokenizeCommandArgs(tail)
            if let first = toks.first, first.contains("codex") && first.hasPrefix("/") {
                toks.removeFirst()
            }
            return toks
        }
        var toks = tokenizeCommandArgs(args)
        if !toks.isEmpty {
            toks.removeFirst()
            if let first = toks.first, first.contains("codex") && first.hasPrefix("/") {
                toks.removeFirst()
            }
        }
        return toks
    }

    private static let codexValueFlags: Set<String> = [
        "-c", "--config", "-C", "--cd", "--cwd", "--working-dir",
        "-m", "--model", "-s", "--sandbox", "-a", "--ask-for-approval",
        "-p", "--profile", "-i", "--image", "-o", "--output-last-message",
        "--color"
    ]

    private static let codexKnownSubcommands: Set<String> = [
        "exec", "e", "review", "resume", "fork", "login", "logout",
        "mcp", "mcp-server", "app-server", "exec-server", "completion", "debug", "apply",
        "sandbox", "features", "cloud", "app", "proxy", "stdio-to-uds", "execpolicy", "login-status"
    ]

    private static func extractFirstCodexSubcommand(fromArgs args: String, executablePath: String) -> String? {
        let tokens = normalizedTokensWithoutArgv0(fromArgs: args, executablePath: executablePath)
        var i = 0
        while i < tokens.count {
            let t = tokens[i]
            if t == "--" { return nil }
            if codexValueFlags.contains(t) {
                i += 2
                continue
            }
            if t.hasPrefix("-") {
                i += 1
                continue
            }
            return codexKnownSubcommands.contains(t) ? t : nil
        }
        return nil
    }

    private static func extractDirectoryFromArgs(_ args: String, executablePath: String) -> String? {
        let tokens = normalizedTokensWithoutArgv0(fromArgs: args, executablePath: executablePath)
        var i = 0
        var seenPositionalNonSubcommand = false
        while i < tokens.count {
            let t = tokens[i]
            if t == "--" || seenPositionalNonSubcommand { break }
            if (t == "-C" || t == "--cd" || t == "--cwd" || t == "--working-dir"), i + 1 < tokens.count {
                let candidate = tokens[i + 1]
                if candidate.hasPrefix("/") {
                    return candidate
                }
                i += 2
                continue
            } else if t.hasPrefix("--cd=") || t.hasPrefix("--cwd=") {
                if let eq = t.firstIndex(of: "=") {
                    let val = String(t[t.index(after: eq)...])
                    if val.hasPrefix("/") { return val }
                }
                i += 1
                continue
            } else if codexValueFlags.contains(t) {
                i += 2
                continue
            } else if t.hasPrefix("-") {
                i += 1
                continue
            } else if codexKnownSubcommands.contains(t) {
                i += 1
                continue
            } else {
                // Reached positional prompt / session UUID argument; stop parsing flags so prompt text cannot spoof options
                seenPositionalNonSubcommand = true
            }
        }
        return nil
    }

    /// Parses only real CLI option flags appearing BEFORE the positional prompt argument.
    private static func extractCodexFlagsBeforePrompt(
        fromArgs args: String,
        executablePath: String
    ) -> (model: String?, accessMode: SandboxAccessMode?) {
        let tokens = normalizedTokensWithoutArgv0(fromArgs: args, executablePath: executablePath)
        var model: String?
        var accessMode: SandboxAccessMode?

        var i = 0
        while i < tokens.count {
            let t = tokens[i]
            if t == "--" { break }
            if (t == "-m" || t == "--model"), i + 1 < tokens.count {
                model = tokens[i + 1]
                i += 2
                continue
            }
            if (t == "-s" || t == "--sandbox"), i + 1 < tokens.count {
                accessMode = SandboxAccessMode.parse(tokens[i + 1])
                i += 2
                continue
            }
            if codexValueFlags.contains(t) {
                i += 2
                continue
            }
            if t == "--full-auto" && accessMode == nil {
                accessMode = .workspaceWrite
                i += 1
                continue
            }
            if t == "--dangerously-bypass-approvals-and-sandbox" || t == "--yolo" {
                accessMode = .fullAccess
                i += 1
                continue
            }
            if t.hasPrefix("--sandbox=") {
                accessMode = SandboxAccessMode.parse(String(t.dropFirst("--sandbox=".count)))
                i += 1
                continue
            }
            if t.hasPrefix("--model=") {
                model = String(t.dropFirst("--model=".count))
                i += 1
                continue
            }
            if t.hasPrefix("-") {
                i += 1
                continue
            }
            if codexKnownSubcommands.contains(t) {
                if t == "review" && accessMode == nil {
                    accessMode = .readOnly
                }
                i += 1
                continue
            }
            // If token is a UUID (e.g. `codex exec fork <uuid> <prompt>`), skip UUID, otherwise we reached the prompt text — stop!
            if UUID(uuidString: t) != nil {
                i += 1
                continue
            }
            break
        }
        return (model, accessMode)
    }

    private static func tokenizeCommandArgs(_ line: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inSingle = false
        var inDouble = false
        var escaped = false

        for ch in line {
            if escaped {
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" && !inSingle {
                escaped = true
                continue
            }
            if ch == "'" && !inDouble {
                inSingle.toggle()
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
                continue
            }
            if ch.isWhitespace && !inSingle && !inDouble {
                if !current.isEmpty {
                    tokens.append(current)
                    current.removeAll(keepingCapacity: true)
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    // MARK: - Antigravity display metadata

    private struct AntigravityTool {
        let cwd: String
        let args: String

        func matches(id: String) -> Bool {
            guard cwd.contains(id) || args.contains(id) else { return false }
            let pattern = #"(?<![a-zA-Z0-9_-])"# + NSRegularExpression.escapedPattern(for: id) + #"(?![a-zA-Z0-9_-])"#
            return cwd.range(of: pattern, options: .regularExpression) != nil ||
                args.range(of: pattern, options: .regularExpression) != nil
        }
    }

    private struct TranscriptSummary {
        let inode: UInt64
        let size: Int64
        let seconds: Int
        let nanos: Int
        var modified: Date {
            Date(timeIntervalSince1970: Double(seconds) + Double(nanos) / 1_000_000_000)
        }
        var hasRecord = false
        var finished = false
        var model: String?
        var usage: TokenUsageInfo?
    }

    private static let readFlags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC

    // Each path component is opened relative to its verified parent, including the conversation directory.
    func openLocalFile(_ components: [String]) throws -> Int32 {
        guard let filename = components.last else { throw POSIXError(.EINVAL) }
        let flags = Self.readFlags
        var parent = Darwin.open(homeDir, flags | O_DIRECTORY)
        guard parent >= 0 else { throw POSIXError(.EIO) }
        defer { Darwin.close(parent) }
        for part in components.dropLast() {
            let next = Darwin.openat(parent, part, flags | O_DIRECTORY)
            guard next >= 0 else { throw POSIXError(errno == ENOENT ? .ENOENT : .EIO) }
            Darwin.close(parent)
            parent = next
        }
        let fd = Darwin.openat(parent, filename, flags)
        guard fd >= 0 else { throw POSIXError(errno == ENOENT ? .ENOENT : .EIO) }
        return fd
    }

    private func readTranscript(folder: String, id: String) throws -> TranscriptSummary? {
        let fd: Int32
        do {
            fd = try openLocalFile([".gemini", folder, "brain", id, ".system_generated", "logs", "transcript.jsonl"])
        } catch POSIXError.ENOENT {
            return nil
        }
        let key = "\(folder)/\(id)"
        defer { Darwin.close(fd) }
        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size >= 0 else {
            throw POSIXError(.EIO)
        }
        var summary = TranscriptSummary(inode: st.st_ino, size: st.st_size,
                                        seconds: st.st_mtimespec.tv_sec, nanos: st.st_mtimespec.tv_nsec)
        if let cached = transcriptCache[key], cached.inode == summary.inode, cached.size == summary.size,
           cached.seconds == summary.seconds, cached.nanos == summary.nanos {
            return cached
        }
        let length = min(48 * 1024, Int(st.st_size))
        let offset = UInt64(st.st_size) - UInt64(length)
        guard let data = Self.preadBounded(fd: fd, offset: offset, maxCount: length), data.count == length else {
            throw POSIXError(.EIO)
        }
        // Ignore a truncated first line when the tail starts mid-record.
        let lines = data.split(separator: 0x0A, omittingEmptySubsequences: false)
        for line in lines.dropFirst(offset == 0 ? 0 : 1).reversed() where !line.isEmpty {
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            let type = obj["type"] as? String
            if type == "TOKEN_COUNT" || type == "TOKEN_USAGE" || type == "USAGE_UPDATE" { continue }
            let planner = type == "PLANNER_RESPONSE"
            if !summary.hasRecord {
                summary.hasRecord = true
                let calls = obj["tool_calls"]
                let noTools = calls == nil || calls is NSNull || (calls as? [Any])?.isEmpty == true
                summary.finished = planner && obj["status"] as? String == "DONE" && noTools
            }
            if summary.model == nil, let model = obj["model"] as? String, !model.isEmpty {
                summary.model = model
            }
            if summary.usage == nil, planner, let input = obj["input_tokens"] as? Int, input >= 0 {
                let cached = max(0, obj["cache_read_tokens"] as? Int ?? 0)
                let output = max(0, obj["output_tokens"] as? Int ?? 0)
                guard input <= Int.max - cached, input + cached <= Int.max - output else { continue }
                summary.usage = TokenUsageInfo(
                    contextUsedTokens: input + cached + output, contextWindowTokens: 1_048_576,
                    lastInputTokens: input + cached, lastCachedTokens: cached, lastOutputTokens: output
                )
            }
            if summary.model != nil && summary.usage != nil { break }
        }
        if transcriptCache[key] == nil, transcriptCache.count >= maxCacheEntries,
           let oldest = transcriptCache.min(by: { $0.value.modified < $1.value.modified })?.key {
            transcriptCache.removeValue(forKey: oldest)
        }
        transcriptCache[key] = summary
        return summary
    }

    private func selectedAntigravityModel(folder: String) -> String? {
        guard let fd = try? openLocalFile([".gemini", folder, "antigravity_state.pbtxt"]) else { return nil }
        defer { Darwin.close(fd) }
        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
              let data = Self.preadBounded(fd: fd, offset: 0, maxCount: 64 * 1024) else { return nil }
        let field = "last_selected_agent_model"
        for line in data.split(separator: 0x0A) {
            let trimmed = line.drop(while: { $0 == 32 || $0 == 9 })
            guard trimmed.starts(with: field.utf8) else { continue }
            let pair = String(decoding: trimmed, as: UTF8.self).split(separator: ":", maxSplits: 1)
            guard pair.count == 2, pair[0].trimmingCharacters(in: .whitespaces) == field else { continue }
            let value = pair[1].trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            if value.range(of: #"^[a-zA-Z0-9._/-]{1,128}$"#, options: .regularExpression) != nil { return value }
        }
        return nil
    }

    // MARK: - Antigravity Read-Only SQLite Inspection (Sub-Millisecond WAL Read Window)

    private struct AntigravityRow {
        let id: String
        let title: String
        let workspacePath: String
        let lastModified: Date
        let lastUserInput: Date?
    }

    private func fetchAntigravityRows(now: Date, cli: Bool) -> [AntigravityRow]? {
        let folder = cli ? "antigravity-cli" : "antigravity"
        let dbPath = (homeDir as NSString).appendingPathComponent(".gemini/\(folder)/conversation_summaries.db")
        let fm = FileManager.default
        if !fm.fileExists(atPath: dbPath) {
            return []
        }
        guard fm.isReadableFile(atPath: dbPath) else {
            return nil
        }

        struct RawSQLiteStrings {
            let convId: String
            let title: String
            let urisJSON: String
            let modStr: String
            let userStr: String
        }

        let fetchedRows: [RawSQLiteStrings]? = {
            var db: OpaquePointer?
            let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
            let openRC = sqlite3_open_v2(dbPath, &db, flags, nil)
            guard openRC == SQLITE_OK, let dbConn = db else {
                if let db = db { sqlite3_close(db) }
                return nil
            }
            defer { sqlite3_close(dbConn) }

            sqlite3_busy_timeout(dbConn, 20)
            _ = sqlite3_exec(dbConn, "PRAGMA query_only = ON;", nil, nil, nil)

            let sql = """
            SELECT conversation_id, title, workspace_uris, last_modified_time, last_user_input_time
            FROM conversation_summaries
            WHERE killed = 0 AND status = 'CASCADE_RUN_STATUS_RUNNING'
              AND COALESCE(parent_conversation_id, '') = ''
              AND (?1 OR COALESCE(source, '') != 'CORTEX_TRAJECTORY_SOURCE_CLI')
            ORDER BY last_modified_time DESC
            LIMIT 12;
            """

            var stmt: OpaquePointer?
            let prepRC = sqlite3_prepare_v2(dbConn, sql, -1, &stmt, nil)
            guard prepRC == SQLITE_OK, let statement = stmt else {
                if let stmt = stmt { sqlite3_finalize(stmt) }
                return nil
            }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int(statement, 1, cli ? 1 : 0)

            var out: [RawSQLiteStrings] = []
            out.reserveCapacity(12)
            while true {
                let rc = sqlite3_step(statement)
                if rc == SQLITE_ROW {
                    out.append(RawSQLiteStrings(
                        convId: Self.sqliteText(statement, col: 0),
                        title: Self.sqliteText(statement, col: 1),
                        urisJSON: Self.sqliteText(statement, col: 2),
                        modStr: Self.sqliteText(statement, col: 3),
                        userStr: Self.sqliteText(statement, col: 4)
                    ))
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    return nil
                }
            }
            return out
        }()

        guard let rawRows = fetchedRows else { return nil }

        var rows: [AntigravityRow] = []
        rows.reserveCapacity(rawRows.count)
        for r in rawRows {
            guard r.convId.range(of: #"^[a-zA-Z0-9_-]{1,128}$"#, options: .regularExpression) != nil,
                  let modDate = Self.parseFlexibleTimestamp(r.modStr), modDate <= now.addingTimeInterval(2) else { continue }
            let clampedMod = min(modDate, now)
            let userDate = Self.parseFlexibleTimestamp(r.userStr).map { min($0, now) }
            let wsPath = parseFirstWorkspacePath(fromJSON: r.urisJSON)
            rows.append(AntigravityRow(
                id: r.convId,
                title: r.title,
                workspacePath: wsPath,
                lastModified: clampedMod,
                lastUserInput: userDate
            ))
        }

        return rows
    }

    private func queryAntigravityConversations(
        now: Date, activeTools: [AntigravityTool], cli: Bool = false
    ) -> [AITaskItem] {
        // Cache desktop candidates only. Every poll rechecks their completion and freshness.
        let rows: [AntigravityRow]
        if let fetched = fetchAntigravityRows(now: now, cli: cli) {
            rows = fetched
            if !cli {
                lastValidAntigravityRows = fetched
                lastValidAntigravitySampledAt = now
            }
        } else {
            guard !cli, let sampled = lastValidAntigravitySampledAt,
                  now.timeIntervalSince(sampled) <= 120 else { return [] }
            rows = lastValidAntigravityRows
        }

        var results: [AITaskItem] = []
        let folder = cli ? "antigravity-cli" : "antigravity"
        lazy var selectedModel = selectedAntigravityModel(folder: folder)
        for row in rows {
            let transcript: TranscriptSummary?
            do {
                transcript = try readTranscript(folder: folder, id: row.id)
            } catch {
                // An unsafe or unreadable transcript is not a missing transcript.
                continue
            }
            guard transcript?.finished != true else { continue }

            // Direct tools need an exact conversation ID. Several turns may share a workspace.
            let tool = activeTools.first { $0.matches(id: row.id) }
            let workspace = row.workspacePath.isEmpty ? (tool?.cwd ?? "") : row.workspacePath
            var last = min(now, transcript?.modified ?? row.lastModified)
            let window: TimeInterval = cli ? 120 : 45
            if transcript == nil, now.timeIntervalSince(last) > window, UUID(uuidString: row.id) != nil {
                // A missing transcript may have a live step DB while the summary lags.
                let base = homeDir + "/.gemini/\(folder)/conversations/\(row.id).db"
                for path in [base, base + "-wal"] {
                    var st = Darwin.stat()
                    if Darwin.lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG {
                        let change = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
                        last = max(last, min(change, now))
                    }
                }
            }
            guard now.timeIntervalSince(last) <= window || tool != nil else { continue }

            let title = row.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let model = transcript?.hasRecord == true ? transcript?.model : selectedModel
            results.append(AITaskItem(
                id: "ag-conv|\(row.id)",
                projectName: deriveProjectName(fromPath: workspace, fallbackTitle: title.isEmpty ? "反重力会话" : title),
                workingDirectory: workspace,
                executor: .antigravity,
                state: .running,
                startedAt: row.lastUserInput ?? row.lastModified,
                lastActiveAt: last,
                viaMCP: false,
                viaAntigravity: false,
                accessMode: nil,
                modelName: model,
                agentDetail: cli ? "agy CLI" : nil,
                tokenUsage: transcript?.usage
            ))
        }
        return results
    }

    private func parseFirstWorkspacePath(fromJSON raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty,
           let data = trimmed.data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [String],
           let first = arr.first {
            if let url = URL(string: first), url.isFileURL {
                return Self.normalizePath(url.path)
            }
            if first.hasPrefix("file://") {
                let stripped = String(first.dropFirst("file://".count))
                return Self.normalizePath(stripped.removingPercentEncoding ?? stripped)
            }
        }
        return ""
    }

    private static func sqliteText(_ stmt: OpaquePointer, col: Int32) -> String {
        guard let cStr = sqlite3_column_text(stmt, col) else { return "" }
        return String(cString: cStr)
    }

    // MARK: - Symlink-Proof `openat` Incremental `~/.codex/sessions/` Scanner

    /// Returns `[]` when `~/.codex/sessions` does not exist yet, or `nil` on unexpected read error.
    private func scanRecentCodexSessions(now: Date) -> [CodexSessionRecord]? {
        let codexPath = (homeDir as NSString).appendingPathComponent(".codex")
        if !FileManager.default.fileExists(atPath: codexPath) {
            return []
        }

        let dirFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let homeFD = Darwin.open(homeDir, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard homeFD >= 0 else { return nil }
        defer { Darwin.close(homeFD) }

        let codexFD = Darwin.openat(homeFD, ".codex", dirFlags)
        guard codexFD >= 0 else {
            return errno == ENOENT ? [] : nil
        }
        defer { Darwin.close(codexFD) }

        let sessionsFD = Darwin.openat(codexFD, "sessions", dirFlags)
        guard sessionsFD >= 0 else {
            return errno == ENOENT ? [] : nil
        }
        defer { Darwin.close(sessionsFD) }

        guard let yearNames = Self.listDirectoryNames(fd: sessionsFD)?
            .filter(Self.isValidYearComponent)
            .sorted(by: >) else {
            return nil
        }

        struct OpenCandidateFile {
            let virtualPath: String
            let sessionId: String
            let dayFDIndex: Int
            let fileName: String
            let mtime: Date
            let size: UInt64
            let inode: UInt64
        }

        var openedDayFDs: [Int32] = []
        defer {
            for fd in openedDayFDs {
                Darwin.close(fd)
            }
        }

        var candidates: [OpenCandidateFile] = []

        outerLoop: for year in yearNames.prefix(2) {
            let yearFD = Darwin.openat(sessionsFD, year, dirFlags)
            guard yearFD >= 0 else {
                if errno == ENOENT { continue }
                return nil
            }
            defer { Darwin.close(yearFD) }

            guard let rawMonths = Self.listDirectoryNames(fd: yearFD) else { return nil }
            let months = rawMonths.filter(Self.isValidMonthComponent).sorted(by: >)

            for month in months.prefix(2) {
                let monthFD = Darwin.openat(yearFD, month, dirFlags)
                guard monthFD >= 0 else {
                    if errno == ENOENT { continue }
                    return nil
                }
                defer { Darwin.close(monthFD) }

                guard let rawDays = Self.listDirectoryNames(fd: monthFD) else { return nil }
                let days = rawDays.filter(Self.isValidDayComponent).sorted(by: >)

                for day in days.prefix(2) {
                    let dayFD = Darwin.openat(monthFD, day, dirFlags)
                    guard dayFD >= 0 else {
                        if errno == ENOENT { continue }
                        return nil
                    }
                    let dayIdx = openedDayFDs.count
                    openedDayFDs.append(dayFD)

                    guard let rawFiles = Self.listDirectoryNames(fd: dayFD) else { return nil }
                    let fileNames = rawFiles.filter { $0.hasSuffix(".jsonl") && !$0.hasPrefix(".") }

                    for fname in fileNames {
                        var st = Darwin.stat()
                        guard Darwin.fstatat(dayFD, fname, &st, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
                        guard (st.st_mode & S_IFMT) == S_IFREG else { continue }

                        let mtimeSec = TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
                        let clampedMtime = min(Date(timeIntervalSince1970: mtimeSec), now)
                        guard now.timeIntervalSince(clampedMtime) <= (restoringQuota ? 7 * 86400 : 600) else { continue }

                        let fsize = UInt64(max(0, st.st_size))
                        let ino = UInt64(st.st_ino)
                        let vpath = "\(codexPath)/sessions/\(year)/\(month)/\(day)/\(fname)"
                        let sid = String(fname.dropLast(".jsonl".count))
                        candidates.append(OpenCandidateFile(
                            virtualPath: vpath,
                            sessionId: sid,
                            dayFDIndex: dayIdx,
                            fileName: fname,
                            mtime: clampedMtime,
                            size: fsize,
                            inode: ino
                        ))
                    }

                    if openedDayFDs.count >= 2 {
                        break outerLoop
                    }
                }
            }
        }

        candidates.sort { $0.mtime > $1.mtime }
        if candidates.count > 12 {
            candidates = Array(candidates.prefix(12))
        }

        var records: [CodexSessionRecord] = []
        records.reserveCapacity(candidates.count)

        // On launch only, allow older tails to restore the quota, never task state.
        restoringQuota = false
        for cand in candidates {
            let quotaOnly = now.timeIntervalSince(cand.mtime) > 600
            if quotaOnly && latestQuota != nil { break }
            if let cached = codexSessionCache[cand.virtualPath],
               cached.inode == cand.inode,
               cached.fileSize == cand.size,
               cached.parsedOffset == cand.size,
               abs(cached.fileModifiedAt.timeIntervalSince(cand.mtime)) < 0.001 {
                records.append(cached)
                continue
            }

            let dayFD = openedDayFDs[cand.dayFDIndex]
            if let updated = readCodexSessionViaOpenAt(
                dayFD: dayFD,
                fileName: cand.fileName,
                virtualPath: cand.virtualPath,
                sessionId: cand.sessionId,
                mtime: cand.mtime,
                now: now,
                previous: codexSessionCache[cand.virtualPath]
            ) {
                if quotaOnly { continue }
                codexSessionCache[cand.virtualPath] = updated
                records.append(updated)
            } else if let prev = codexSessionCache[cand.virtualPath], prev.inode == cand.inode {
                records.append(prev)
            }
        }

        return records
    }

    static func listDirectoryNames(fd: Int32) -> [String]? {
        let dupFD = Darwin.dup(fd)
        guard dupFD >= 0 else { return nil }
        guard let dirPtr = Darwin.fdopendir(dupFD) else {
            Darwin.close(dupFD)
            return nil
        }
        defer { Darwin.closedir(dirPtr) }

        var names: [String] = []
        while true {
            errno = 0
            guard let entryPtr = Darwin.readdir(dirPtr) else {
                if errno != 0 {
                    return nil
                }
                break
            }
            let nameLen = Int(entryPtr.pointee.d_namlen)
            let name = withUnsafePointer(to: entryPtr.pointee.d_name) { tuplePtr -> String in
                let rawPtr = UnsafeRawPointer(tuplePtr).assumingMemoryBound(to: UInt8.self)
                let buf = UnsafeBufferPointer(start: rawPtr, count: nameLen)
                return String(decoding: buf, as: UTF8.self)
            }
            if name != "." && name != ".." && !name.isEmpty {
                names.append(name)
            }
        }
        return names
    }

    private static func isValidYearComponent(_ s: String) -> Bool {
        s.count == 4 && s.allSatisfy(\.isASCIIWholeDigit)
    }

    private static func isValidMonthComponent(_ s: String) -> Bool {
        guard s.count == 2, s.allSatisfy(\.isASCIIWholeDigit), let m = Int(s) else { return false }
        return (1...12).contains(m)
    }

    private static func isValidDayComponent(_ s: String) -> Bool {
        guard s.count == 2, s.allSatisfy(\.isASCIIWholeDigit), let d = Int(s) else { return false }
        return (1...31).contains(d)
    }

    private func readCodexSessionViaOpenAt(
        dayFD: Int32,
        fileName: String,
        virtualPath: String,
        sessionId: String,
        mtime: Date,
        now: Date,
        previous: CodexSessionRecord?
    ) -> CodexSessionRecord? {
        // O_NONBLOCK prevents blocking even if file were replaced with a FIFO; O_NOFOLLOW rejects symlinks
        let fd = Darwin.openat(dayFD, fileName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }

        let inode = UInt64(st.st_ino)
        let actualSize = UInt64(max(0, st.st_size))
        let fstatMtimeSec = TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
        let actualMtime = min(Date(timeIntervalSince1970: fstatMtimeSec), now)

        let canAppendIncrementally = (previous != nil) &&
            (previous!.inode == inode) &&
            (actualSize >= previous!.parsedOffset) &&
            ((actualSize - previous!.parsedOffset) <= 65_536)

        var record: CodexSessionRecord
        if canAppendIncrementally, let prev = previous {
            record = prev
        } else {
            let sameInode = (previous?.inode == inode) && actualSize >= (previous?.parsedOffset ?? 0)
            record = CodexSessionRecord(
                filePath: virtualPath,
                sessionId: sessionId,
                inode: inode,
                cwd: sameInode ? (previous?.cwd ?? "") : "",
                originator: sameInode ? (previous?.originator ?? "") : "",
                isAuxiliary: sameInode ? (previous?.isAuxiliary ?? false) : false,
                isExecSource: sameInode ? (previous?.isExecSource ?? false) : false,
                isTerminal: sameInode ? (previous?.isTerminal ?? false) : false,
                sessionStartedAt: sameInode ? previous?.sessionStartedAt : nil,
                model: sameInode ? previous?.model : nil,
                tokenUsage: sameInode ? previous?.tokenUsage : nil,
                accessMode: sameInode ? previous?.accessMode : nil,
                // Preserve prior known turnState across >64KB jumps unless superseded by newly parsed tail events
                turnState: sameInode ? (previous?.turnState ?? .unknown) : .unknown,
                lastTaskStartedAt: sameInode ? previous?.lastTaskStartedAt : nil,
                lastActivityAt: sameInode ? previous?.lastActivityAt : nil,
                fileModifiedAt: actualMtime,
                fileSize: actualSize,
                parsedOffset: 0,
                trailingPartialBytes: Data()
            )
        }
        record.fileModifiedAt = max(mtime, actualMtime)
        record.fileSize = actualSize

        // 1. Parse head chunk once if session_meta wasn't populated yet
        if record.sessionStartedAt == nil && actualSize > 2_097_152 {
            if let headData = Self.preadBounded(fd: fd, offset: 0, maxCount: 131_072), !headData.isEmpty {
                let headText = String(decoding: headData, as: UTF8.self)
                var lineIndex = 0
                headText.enumerateLines { line, stop in
                    lineIndex += 1
                    if lineIndex > 1 { stop = true; return }
                    self.applyCodexJSONLine(line, to: &record, isTailPass: false)
                }
            }
        }

        // On cold start recover the latest turn rather than timing the entire chat.
        // Unchanged sessions use the cache. After a large append read only the new part.
        let maxWindow: UInt64 = 2_097_152
        let priorOffset = previous.flatMap {
            $0.inode == inode && $0.parsedOffset <= actualSize ? $0.parsedOffset : nil
        } ?? 0
        let tailWindow = min(actualSize - priorOffset, maxWindow)
        let readStartOffset: UInt64
        var dropLeadingPartialLine = false

        if canAppendIncrementally {
            readStartOffset = record.parsedOffset
        } else if actualSize > tailWindow {
            readStartOffset = actualSize - tailWindow
            dropLeadingPartialLine = readStartOffset != priorOffset || !(previous?.trailingPartialBytes.isEmpty ?? true)
            record.trailingPartialBytes.removeAll(keepingCapacity: false)
        } else {
            readStartOffset = 0
            record.trailingPartialBytes.removeAll(keepingCapacity: false)
        }

        let bytesNeeded = Int(min(maxWindow, actualSize >= readStartOffset ? (actualSize - readStartOffset) : 0))
        if bytesNeeded > 0 {
            guard let chunk = Self.preadBounded(fd: fd, offset: readStartOffset, maxCount: bytesNeeded), !chunk.isEmpty else {
                return nil
            }
            record.parsedOffset = readStartOffset + UInt64(chunk.count)

            var combinedBytes = record.trailingPartialBytes
            combinedBytes.append(chunk)

            var sliceStart = 0
            if dropLeadingPartialLine {
                if let firstNL = combinedBytes.firstIndex(of: 0x0A) {
                    sliceStart = firstNL + 1
                } else {
                    // Discard a partial leading record without decoding its contents.
                    record.trailingPartialBytes.removeAll(keepingCapacity: false)
                    sliceStart = combinedBytes.count
                }
            }

            var cursor = sliceStart
            while cursor < combinedBytes.count {
                if let nlIdx = combinedBytes[cursor...].firstIndex(of: 0x0A) {
                    var lineEnd = nlIdx
                    if lineEnd > cursor && combinedBytes[lineEnd - 1] == 0x0D {
                        lineEnd -= 1
                    }
                    if lineEnd > cursor && lineEnd - cursor <= 131_072 {
                        let bytes = combinedBytes[cursor..<lineEnd]
                        let prefix = String(decoding: bytes.prefix(160), as: UTF8.self)
                        // Compact quota events may serialize the whole payload before "type".
                        if bytes.count <= 4096 || prefix.contains("\"event_msg\"") || prefix.contains("\"turn_context\"") ||
                            prefix.contains("\"session_meta\"") || record.sessionStartedAt == nil {
                            applyCodexJSONLine(String(decoding: bytes, as: UTF8.self), to: &record, isTailPass: true)
                        }
                    }
                    cursor = nlIdx + 1
                } else {
                    break
                }
            }

            if cursor < combinedBytes.count {
                let remaining = combinedBytes.count - cursor
                if remaining <= 32_768 {
                    record.trailingPartialBytes = Data(combinedBytes[cursor..<combinedBytes.count])
                } else {
                    // Oversized incomplete line (>32KB, e.g. large base64 tool output): don't buffer in RAM
                    record.trailingPartialBytes.removeAll(keepingCapacity: false)
                }
            } else {
                record.trailingPartialBytes.removeAll(keepingCapacity: false)
            }
        } else {
            record.parsedOffset = actualSize
        }

        if record.model == "codex-auto-review" {
            record.isAuxiliary = true
        }
        return record
    }

    static func preadBounded(fd: Int32, offset: UInt64, maxCount: Int) -> Data? {
        guard maxCount > 0 else { return Data() }
        var out = Data()
        out.reserveCapacity(min(maxCount, 16_384))
        var temp = [UInt8](repeating: 0, count: min(maxCount, 16_384))
        var curOffset = off_t(offset)
        var remaining = maxCount

        while remaining > 0 {
            let toRead = min(remaining, temp.count)
            let n = Darwin.pread(fd, &temp, toRead, curOffset)
            if n > 0 {
                out.append(temp, count: n)
                curOffset += off_t(n)
                remaining -= n
            } else if n == 0 {
                break
            } else {
                if errno == EINTR { continue }
                return out.isEmpty ? nil : out
            }
        }
        return out
    }

    private static func codexUsage(_ payload: [String: Any], previous: TokenUsageInfo?) -> TokenUsageInfo? {
        var usage = previous
        if let info = payload["info"] as? [String: Any],
           let last = info["last_token_usage"] as? [String: Any],
           let used = last["total_tokens"] as? Int, used >= 0 {
            let window = info["model_context_window"] as? Int ?? 258_400
            let total = info["total_token_usage"] as? [String: Any]
            usage = TokenUsageInfo(
                contextUsedTokens: used, contextWindowTokens: window > 0 ? window : 258_400,
                lastInputTokens: last["input_tokens"] as? Int,
                lastCachedTokens: last["cached_input_tokens"] as? Int,
                lastOutputTokens: last["output_tokens"] as? Int,
                sessionTotalTokens: total?["total_tokens"] as? Int ?? previous?.sessionTotalTokens
            )
        }
        return usage
    }

    private func applyCodexJSONLine(_ line: String, to record: inout CodexSessionRecord, isTailPass: Bool) {
        guard line.contains("\"session_meta\"") ||
              line.contains("\"turn_context\"") ||
              line.contains("\"event_msg\"") else {
            return
        }
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else {
            return
        }
        let lineTimestamp = (obj["timestamp"] as? String).flatMap(Self.parseFlexibleTimestamp)
        let payload = obj["payload"] as? [String: Any] ?? [:]

        switch type {
        case "session_meta":
            if payload["parent_thread_id"] is String || (payload["source"] as? [String: Any])?["subagent"] != nil {
                record.isAuxiliary = true
            }
            if let cwd = payload["cwd"] as? String, !cwd.isEmpty {
                record.cwd = Self.normalizePath(cwd)
            }
            if let orig = payload["originator"] as? String {
                record.originator = orig
                if orig.lowercased().contains("exec") || orig.lowercased().contains("mcp") {
                    record.isExecSource = true
                }
            }
            if let ts = (payload["timestamp"] as? String).flatMap(Self.parseFlexibleTimestamp) ?? lineTimestamp {
                record.sessionStartedAt = ts
            }
            if let sourceStr = payload["source"] as? String {
                if sourceStr == "cli" { record.isTerminal = true }
                if sourceStr == "exec" || sourceStr == "mcp" {
                    record.isExecSource = true
                }
            }

        case "turn_context":
            if let cwd = payload["cwd"] as? String, !cwd.isEmpty {
                record.cwd = Self.normalizePath(cwd)
            }
            if let model = payload["model"] as? String, !model.isEmpty {
                record.model = model
            }
            if let sb = payload["sandbox_policy"] as? [String: Any],
               let sbType = sb["type"] as? String {
                record.accessMode = SandboxAccessMode.parse(sbType)
            } else if let sbStr = payload["sandbox_policy"] as? String {
                record.accessMode = SandboxAccessMode.parse(sbStr)
            }
        case "event_msg":
            guard isTailPass, let evType = payload["type"] as? String else { break }
            if evType == "token_count" {
                // Bookkeeping never starts, resumes or extends a turn.
                record.tokenUsage = Self.codexUsage(payload, previous: record.tokenUsage)
                if let stamp = lineTimestamp, stamp <= record.fileModifiedAt.addingTimeInterval(5),
                   stamp >= (latestQuota?.sampledAt ?? .distantPast),
                   let limits = payload["rate_limits"] as? [String: Any],
                   let quota = CodexQuota(limits, at: stamp) {
                    latestQuota = quota
                }
                break
            }
            guard let ts = lineTimestamp else { break }
            switch evType {
            case "task_started", "turn_started", "user_message", "user_input_response", "approval_response":
                record.turnState = .running
                record.lastTaskStartedAt = ts
                record.lastActivityAt = ts
            case "task_complete", "turn_complete", "turn_aborted", "task_failed", "shutdown_complete":
                record.turnState = .completed
            case "request_user_input", "waiting_for_input", "exec_approval_request", "apply_patch_approval_request":
                record.turnState = .waiting
            case "exec_command_begin", "mcp_tool_call_begin", "patch_apply_begin":
                record.turnState = .running
                record.lastActivityAt = ts
            case "item_completed", "agent_message", "agent_reasoning", "exec_command_end", "mcp_tool_call_end":
                if record.turnState == .unknown { record.turnState = .running }
                if record.turnState == .running { record.lastActivityAt = ts }
            default:
                break
            }

        default:
            break
        }
    }

    /// Include completed/waiting turns so a still-open CLI cannot revive those rows.
    private func matchActiveCodexSession(
        forCwd cwd: String,
        processStartedAt: Date,
        sessions: [CodexSessionRecord],
        excluding claimedIds: Set<String>
    ) -> CodexSessionRecord? {
        guard !cwd.isEmpty else { return nil }
        let norm = Self.normalizePath(cwd)

        let candidates = sessions.filter { s in
            guard !claimedIds.contains(s.sessionId), s.cwd == norm,
                  s.isExecSource || s.isTerminal else { return false }
            return s.fileModifiedAt >= processStartedAt.addingTimeInterval(-2)
        }
        return candidates.min {
            abs(($0.lastTaskStartedAt ?? $0.fileModifiedAt).timeIntervalSince(processStartedAt)) <
            abs(($1.lastTaskStartedAt ?? $1.fileModifiedAt).timeIntervalSince(processStartedAt))
        }
    }

    private func isRecent(_ session: CodexSessionRecord, now: Date) -> Bool {
        guard let last = session.lastActivityAt else { return false }
        let age = now.timeIntervalSince(last)
        return age >= -2 && age <= codexActiveWindowSeconds
    }

    // MARK: - Non-Blocking `DispatchSourceRead` Subprocess Runner (Zero Stuck Threads, Zero Leaked FDs)

    /// Run only the signed Google CLI, on the dedicated quota queue.
    static func readAntigravityQuota() -> AntigravityQuota? {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/agy")
        let rule = #"anchor apple generic and certificate leaf[subject.OU] = "EQHXZ8M8AV" and identifier "cli""#
        guard signedExecutable(url, rule: rule),
              let output = runSubprocess(executable: url.path, arguments: ["usage", "--json"], timeout: 20)
        else { return nil }
        return AntigravityQuota(json: output, at: Date())
    }

    static func readGrokQuota() -> GrokQuota? {
        guard let url = grokExecutable(),
              let response = runSubprocess(executable: url.path, arguments: ["usage","--json"], timeout: 30)
        else { return nil }
        return GrokQuota(json: response, at: Date())
    }

    static func readGrokCloud() -> GrokCloud? {
        guard let url = grokExecutable(),
              let response = runSubprocess(executable: url.path,
                  arguments: ["cloud","list","--status","running","--format","json","--limit","64"],
                  timeout: 12, allowEmpty: true) else { return nil }
        return GrokCloud.parse(response)
    }

    private static func readCopilotCloud() -> CopilotCloud? {
        guard let approved = UserDefaults.standard.data(forKey: CopilotCloud.identityKey),
              let url = CopilotCloud.executable(), CopilotCloud.identity(url) == approved,
              let response = runSubprocess(executable: url.path,
                  arguments: ["api","--hostname","github.com","--method","GET",
                              "-H","X-GitHub-Api-Version: 2026-03-10",
                              "/agents/tasks?state=in_progress&per_page=100&is_archived=false",
                              "--jq","{tasks: [.tasks[] | {id,state,archived_at}]}"], timeout: 12)
        else { return nil }
        return CopilotCloud.parse(response)
    }

    private static func grokExecutable() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let paths = ["Library/Application Support/com.yuan.AIStatusMiniBoard/Tools/grok",
                     ".local/bin/grok", ".grok/bin/grok"]
        let requirement = #"anchor apple generic and certificate leaf[subject.OU] = "5Y6N3AJ54S" and identifier "agent-host-2.0.31-macos-aarch64""#
        for path in paths {
            let url = home.appendingPathComponent(path).resolvingSymlinksInPath()
            guard FileManager.default.isExecutableFile(atPath: url.path),
                  signedExecutable(url, rule: requirement) else { continue }
            return url
        }
        return nil
    }

    private static func signedExecutable(_ url: URL, rule: String) -> Bool {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let flags = SecCSFlags(rawValue: 0)
        guard SecStaticCodeCreateWithPath(url as CFURL, flags, &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, flags, &requirement) == errSecSuccess, let requirement
        else { return false }
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }

    private static func runSubprocess(executable: String, arguments: [String], timeout: TimeInterval, allowEmpty: Bool = false) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        final class PipeAccumulator: @unchecked Sendable {
            private let lock = NSLock()
            private var data = Data()
            private var overflowed = false
            private var sawEOF = false
            private var hadReadError = false

            func append(_ chunk: UnsafeBufferPointer<UInt8>, limit: Int) {
                lock.lock()
                defer { lock.unlock() }
                guard !overflowed else { return }
                if data.count + chunk.count <= limit {
                    data.append(chunk)
                } else {
                    overflowed = true
                }
            }

            func markEOF() {
                lock.lock()
                sawEOF = true
                lock.unlock()
            }

            func markReadError() {
                lock.lock()
                hadReadError = true
                lock.unlock()
            }

            func takeResult() -> (data: Data, completeAndValid: Bool) {
                lock.lock()
                defer { lock.unlock() }
                return (data, sawEOF && !hadReadError && !overflowed)
            }
        }

        final class OnceGate: @unchecked Sendable {
            private let lock = NSLock()
            private var done = false
            func runOnce(_ body: () -> Void) {
                lock.lock()
                let first = !done
                done = true
                lock.unlock()
                if first { body() }
            }
        }

        let exitSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            exitSemaphore.signal()
        }

        do {
            try process.run()
        } catch {
            try? stdoutPipe.fileHandleForReading.close()
            try? stdoutPipe.fileHandleForWriting.close()
            return nil
        }

        // Duplicate read descriptor so DispatchSourceRead owns its exact lifecycle and closes it in cancelHandler
        let readFD = Darwin.dup(stdoutPipe.fileHandleForReading.fileDescriptor)
        try? stdoutPipe.fileHandleForReading.close()
        guard readFD >= 0 else {
            if process.isRunning { process.terminate() }
            return nil
        }

        let flags = Darwin.fcntl(readFD, F_GETFL)
        guard flags >= 0, Darwin.fcntl(readFD, F_SETFL, flags | O_NONBLOCK) == 0 else {
            Darwin.close(readFD)
            if process.isRunning { process.terminate() }
            return nil
        }

        let maxBytes = 2 * 1024 * 1024
        let accumulator = PipeAccumulator()
        let eofSemaphore = DispatchSemaphore(value: 0)
        let cancelSemaphore = DispatchSemaphore(value: 0)
        let eofGate = OnceGate()
        let cancelGate = OnceGate()

        let readSource = DispatchSource.makeReadSource(fileDescriptor: readFD, queue: pipeReadQueue)
        let cancelReadSource: @Sendable () -> Void = {
            cancelGate.runOnce {
                readSource.cancel()
            }
        }

        readSource.setEventHandler {
            var buf = [UInt8](repeating: 0, count: 32_768)
            while true {
                let n = Darwin.read(readFD, &buf, buf.count)
                if n > 0 {
                    buf.withUnsafeBufferPointer { ptr in
                        let slice = UnsafeBufferPointer(rebasing: ptr[0..<n])
                        accumulator.append(slice, limit: maxBytes)
                    }
                } else if n == 0 {
                    accumulator.markEOF()
                    eofGate.runOnce { eofSemaphore.signal() }
                    cancelReadSource()
                    break
                } else {
                    let err = errno
                    if err == EINTR { continue }
                    if err == EAGAIN || err == EWOULDBLOCK { break }
                    accumulator.markReadError()
                    eofGate.runOnce { eofSemaphore.signal() }
                    cancelReadSource()
                    break
                }
            }
        }

        readSource.setCancelHandler {
            Darwin.close(readFD)
            eofGate.runOnce { eofSemaphore.signal() }
            cancelSemaphore.signal()
        }

        readSource.resume()

        let pid = process.processIdentifier
        let exitResult = exitSemaphore.wait(timeout: .now() + timeout)

        if exitResult == .timedOut {
            cancelReadSource()
            if process.isRunning {
                process.terminate()
            }
            if exitSemaphore.wait(timeout: .now() + 0.12) == .timedOut {
                if pid > 0 {
                    _ = Darwin.kill(pid, SIGKILL)
                }
                _ = exitSemaphore.wait(timeout: .now() + 0.10)
            }
            _ = cancelSemaphore.wait(timeout: .now() + 0.20)
            return nil
        }

        // Wait for EOF on pipe; if a grandchild kept pipe open past 200ms, cancel & discard partial output
        let reachedEOF = (eofSemaphore.wait(timeout: .now() + 0.20) == .success)
        cancelReadSource()
        _ = cancelSemaphore.wait(timeout: .now() + 0.20)

        let result = accumulator.takeResult()
        guard reachedEOF, result.completeAndValid, process.terminationStatus == 0, allowEmpty || !result.data.isEmpty else {
            return nil
        }
        return String(decoding: result.data, as: UTF8.self)
    }

    // MARK: - Formatting & Path Helpers

    private func deriveProjectName(fromPath rawPath: String, fallbackTitle: String) -> String {
        let norm = Self.normalizePath(rawPath)
        guard !norm.isEmpty && !Self.isTrivialRootPath(norm) else {
            return fallbackTitle
        }
        if norm == homeDir {
            return "~ (主目录)"
        }
        if norm.contains("/.gemini/antigravity/brain/") && norm.hasSuffix("/scratch") {
            if !fallbackTitle.isEmpty && fallbackTitle != "反重力会话" && fallbackTitle != "反重力" {
                return fallbackTitle
            }
            return "scratch (临时目录)"
        }
        let name = URL(fileURLWithPath: norm).lastPathComponent
        return name.isEmpty ? fallbackTitle : name
    }

    private static func isTrivialRootPath(_ path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == "/" || trimmed == "/private/tmp" || trimmed == "/tmp"
    }

    private static func normalizePath(_ path: String) -> String {
        guard !path.isEmpty else { return "" }
        var p = path.trimmingCharacters(in: .whitespacesAndNewlines)
        while p.count > 1 && p.hasSuffix("/") {
            p.removeLast()
        }
        return p
    }

    static func parsePsElapsedTime(_ raw: String) -> TimeInterval {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }

        var days = 0
        var timePart = trimmed
        if let dashIdx = trimmed.firstIndex(of: "-") {
            days = Int(trimmed[..<dashIdx]) ?? 0
            timePart = String(trimmed[trimmed.index(after: dashIdx)...])
        }

        let parts = timePart.split(separator: ":").compactMap { Int($0) }
        var hours = 0, minutes = 0, seconds = 0
        if parts.count == 3 {
            hours = parts[0]; minutes = parts[1]; seconds = parts[2]
        } else if parts.count == 2 {
            minutes = parts[0]; seconds = parts[1]
        } else if parts.count == 1 {
            seconds = parts[0]
        }
        return TimeInterval(((days * 24 + hours) * 60 + minutes) * 60 + seconds)
    }

    private static let isoFractionalFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoPlainFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func parseFlexibleTimestamp(_ raw: String) -> Date? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty || s.hasPrefix("0001-01-01") {
            return nil
        }

        var iso = s
        if iso.count > 10 {
            let idx10 = iso.index(iso.startIndex, offsetBy: 10)
            if iso[idx10] == " " {
                iso.replaceSubrange(idx10...idx10, with: "T")
            }
        }

        if let d = isoFractionalFormatter.date(from: iso) {
            return d
        }

        if let dotIdx = iso.firstIndex(of: ".") {
            let afterDot = iso[iso.index(after: dotIdx)...]
            if let tzIdx = afterDot.firstIndex(where: { $0 == "+" || $0 == "-" || $0 == "Z" }) {
                let frac = afterDot[..<tzIdx]
                let tz = afterDot[tzIdx...]
                let millis = String(frac.prefix(3))
                let normalized = String(iso[..<dotIdx]) + "." + millis + String(tz)
                if let d = isoFractionalFormatter.date(from: normalized) {
                    return d
                }
            }
        }

        return isoPlainFormatter.date(from: iso)
    }
}

private extension Character {
    var isASCIIWholeDigit: Bool {
        guard let ascii = asciiValue else { return false }
        return ascii >= 48 && ascii <= 57
    }
}

private struct SubstringScanner {
    private var rest: Substring

    init(_ string: String) {
        self.rest = Substring(string)
    }

    mutating func nextToken() -> Substring? {
        rest = rest.drop(while: \.isWhitespace)
        guard !rest.isEmpty else { return nil }
        if let ws = rest.firstIndex(where: \.isWhitespace) {
            let tok = rest[..<ws]
            rest = rest[ws...]
            return tok
        } else {
            let tok = rest
            rest = Substring()
            return tok
        }
    }

    func remainingTrimmed() -> Substring {
        rest.drop(while: \.isWhitespace)
    }
}
