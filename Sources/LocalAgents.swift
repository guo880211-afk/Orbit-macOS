import Darwin
import Foundation

extension ProcessAndSessionDetector {
    // A running host can be recognized without being counted as a task.
    struct DesktopActivity {
        var installed: [String: String] = [:]
        var items: [AITaskItem] = []
        var grokBotState: GrokBotState = .closed
        var cloud: [CloudMonitor] = []
        var usage: [String: [ProviderWindow]] = [:]
    }

    func installedCLI(_ binary: String) -> Bool {
        var folders = [homeDir + "/.local/bin", homeDir + "/bin"]
        if homeDir == FileManager.default.homeDirectoryForCurrentUser.path {
            folders += ["/usr/local/bin", "/opt/homebrew/bin"]
        }
        return folders.contains { FileManager.default.isExecutableFile(atPath: $0 + "/" + binary) }
    }

    func isInstalledApp(_ name: String) -> Bool {
        var folders = [homeDir + "/Applications"]
        if homeDir == FileManager.default.homeDirectoryForCurrentUser.path { folders.append("/Applications") }
        return folders.contains { FileManager.default.isExecutableFile(atPath: $0 + "/\(name).app/Contents/MacOS/" + name) }
    }

    static func canQueryAntigravity(homeDir home: String) -> Bool {
        let fm = FileManager.default
        return fm.isExecutableFile(atPath: home + "/.local/bin/agy") &&
            ["antigravity", "antigravity-cli"].contains {
                fm.fileExists(atPath: home + "/.gemini/\($0)/conversation_summaries.db")
            }
    }

    private func statusFile(_ path: [String], now: Date, maxAge: TimeInterval) -> [String: Any]? {
        guard let fd = try? openLocalFile(path) else { return nil }
        defer { Darwin.close(fd) }
        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
              (1...16384).contains(st.st_size),
              (-2...maxAge).contains(now.timeIntervalSince1970 - Double(st.st_mtimespec.tv_sec)),
              let bytes = Self.preadBounded(fd: fd, offset: 0, maxCount: Int(st.st_size)), bytes.count == st.st_size
        else { return nil }
        return try? JSONSerialization.jsonObject(with: bytes) as? [String: Any]
    }

    func desktopAgents(processes: [ProcessEntry], now: Date, liveCLI: Set<String>, liveItems: [AITaskItem],
                       previous: [String: Date]) -> DesktopActivity {
        var result = DesktopActivity()
        func host(_ app: String, _ executable: String) -> ProcessEntry? {
            let suffix = "/\(app).app/Contents/MacOS/" + executable
            return processes.first {
                $0.executablePath.hasSuffix(suffix) && !$0.executablePath.contains("/.Trash/") &&
                    FileManager.default.isExecutableFile(atPath: $0.executablePath)
            }
        }
        func add(_ name: String, key: String, title: String, directory: String = "", stamp: Date) {
            result.items.append(AITaskItem(
                id: key, projectName: title, workingDirectory: directory, executor: .other, state: .running,
                startedAt: previous[key] ?? stamp, lastActiveAt: stamp, viaMCP: false, viaAntigravity: false,
                accessMode: nil, modelName: nil, agentDetail: name, tokenUsage: nil
            ))
        }
        func countValue(_ raw: Any?) -> Int? {
            guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let count = raw as? Int, count >= 0 else { return nil }
            return count
        }
        func fresh(_ info: [String: Any], _ key: String, age: Double) -> Date? {
            guard let ms = info[key] as? Double else { return nil }
            let stamp = Date(timeIntervalSince1970: ms / 1000)
            return (-2...age).contains(now.timeIntervalSince(stamp)) ? min(now, stamp) : nil
        }
        let build = host("Grok Build", "Cursor") ?? host("Grok Build", "Grok Build")
        let buddy = host("WorkBuddy","WorkBuddy") ?? host("WorkBuddy","Electron") ??
            host("WorkBuddy AI","Electron") ?? host("WorkBuddy AI","WorkBuddy AI")
        let apps: [String: ProcessEntry?] = [
            "Gemini": host("Gemini","Gemini"), "Claude": host("Claude","Claude"),
            "WorkBuddy": buddy, "Cursor": host("Cursor","Cursor")
        ]
        if let build { result.installed["Grok Build"] = build.executablePath }
        if build != nil,
           let info = statusFile([".grok","agent-host-daemon","lifecycle","heartbeat.json"], now: now, maxAge: 15),
           let pid = info["pid"] as? Int32,
           processes.contains(where: { $0.pid == pid && $0.executableName == "grok-agents" }),
           let stamp = fresh(info, "wallMs", age: 15), info["stopping"] as? Bool == false,
           let turns = countValue(info["activeTurns"]), turns <= 128 {
            if !liveCLI.contains("Grok") {
                for n in 0..<turns {
                    add("Grok Build", key:"grok-build|\(pid)|\(n)", title: turns == 1 ? "编程任务" : "编程任务 \(n+1)", stamp:stamp)
                }
            }
        }
        if let app = host("Grok Bot", "Grok Bot") {
            result.installed["Grok Bot"] = app.executablePath
            result.grokBotState = grokBotReader(app.pid)
            let key = "grok-bot|\(app.pid)"
            if case .working(let count) = result.grokBotState {
                // A cloud turn can launch several local tools. Do not count those twice.
                for n in 0..<count {
                    add("Grok Bot", key: n == 0 ? key : "\(key)|\(n)",
                        title: count == 1 ? "云端任务" : "云端任务 \(n+1)", stamp: now)
                }
            } else if let info = statusFile([".grokbot","local-exec-daemon.json"], now: now, maxAge: 30),
                      let pid = info["pid"] as? Int32, let stamp = fresh(info, "servingAt", age: 30),
                      processes.contains(where: { $0.pid == pid && $0.ppid == app.pid &&
                          $0.executablePath.hasSuffix("/Grok Bot.app/Contents/Frameworks/Grok Bot Helper.app/Contents/MacOS/Grok Bot Helper") }),
                      let count = countValue(info["inflightCount"]), count > 0 {
                add("Grok Bot", key: key, title: "本地执行", stamp: stamp)
            }
        }

        var provisional = Set<String>()
        for (app, label, root) in [("Claude","Claude Code",".claude"), ("WorkBuddy","WorkBuddy",".codebuddy"),
                                   ("WorkBuddy","WorkBuddy",".workbuddy")] {
            let main = apps[app] ?? nil
            let binaries = app == "Claude" ? ["claude"] : ["workbuddy","codebuddy","cbc"]
            let clients = processes.filter { binaries.contains($0.executableName) && !$0.executablePath.contains(".app/Contents/Frameworks/") }
            if let main { result.installed[app] = main.executablePath }
            guard !liveCLI.contains(label), main != nil || !clients.isEmpty else { continue }
            let age = max(main?.elapsedSeconds ?? 0, clients.map(\.elapsedSeconds).max() ?? 0)
            for turn in recentTurns(in: root, now: now, since: now.addingTimeInterval(-age-2)) {
                let client = clients.first {
                    turn.stamp >= now.addingTimeInterval(-$0.elapsedSeconds-2) &&
                        interactiveMatch($0, file:turn.session, directory:turn.directory)
                }
                let name = client != nil ? label : app
                if let client {
                    result.installed[label] = client.executablePath
                } else {
                    guard let main, turn.stamp >= now.addingTimeInterval(-main.elapsedSeconds-2) else { continue }
                }
                let key = "\(name)|\(turn.session)"
                guard !result.items.contains(where: { $0.id == key }) else { continue }
                if client == nil && turn.userOnly { provisional.insert(key) }
                let title = (turn.directory as NSString).lastPathComponent
                add(name, key:key, title:title.isEmpty ? "会话" : title, directory:turn.directory, stamp:turn.stamp)
            }
        }
        // A status list can mirror both the local log and the CLI. Count only additional
        // confirmed tasks. Never cache activity, including across unavailable reads.
        var meters = [String: (pid: Int32, windows: [ProviderWindow])]()
        for name in MonitorReport.providers {
            guard let app = apps[name] ?? nil else { continue }
            let enabled = cloudEnabled(name)
            let sample = enabled ? cloudReader(name, app.pid) : CloudSample(state: .closed)
            let entry = CloudMonitor(name: name, pid: app.pid, enabled: enabled && sample.state != .disabled, state: sample.state)
            result.installed[entry.brand] = app.executablePath
            result.cloud.append(entry)
            guard enabled, sample.state.canReportUsage else { continue }
            // A closed usage popover can retain the last observation for five minutes.
            // Drop it on quit, access loss, opt-out, reset or PID change.
            if !sample.quotas.isEmpty || visibleMeters[entry.brand] != nil {
                let cache = visibleMeters[entry.brand]
                let prior = cache?.pid == app.pid ? cache?.windows ?? [] : []
                let candidates = sample.quotas.isEmpty ? prior : sample.quotas
                let valid = candidates.filter { $0.isCurrent(at: now) && now.timeIntervalSince($0.sampledAt) < 300 }
                if !valid.isEmpty {
                    result.usage[entry.brand] = valid
                    meters[entry.brand] = (app.pid, valid)
                }
            }
            // A bare user entry can outlive a finished run. Never clear a separate
            // interactive session, explicit running log or independently executing CLI.
            if sample.state == .idle {
                result.items.removeAll { $0.executorName == entry.brand && provisional.contains($0.id) }
            }
            guard case .working(let count) = sample.state, (1...128).contains(count) else { continue }
            let already = (result.items + liveItems).filter {
                WeeklyQuota.Brand(running: $0) == .tool(entry.brand)
            }.count
            if count > already {
                for i in already..<count {
                    add(entry.brand, key: "list|\(name)|\(app.pid)|\(i)",
                        title: count == 1 ? "任务列表" : "任务列表 · \(i+1)", stamp: now)
                }
            }
        }
        visibleMeters = meters
        return result
    }

    // Read only recent project-level JSONL tails, never subagent folders or authentication files.
    private func recentTurns(in root: String, now: Date, since: Date)
        -> [(session: String, directory: String, stamp: Date, userOnly: Bool)] {
        guard let dir = try? openLocalFile([root,"projects"]) else { return [] }
        defer { Darwin.close(dir) }
        var candidates: [(String, String, Int)] = []
        for folder in (Self.listDirectoryNames(fd: dir) ?? []).prefix(64) where !folder.hasPrefix(".") {
            guard let project = try? openLocalFile([root,"projects",folder]) else { continue }
            defer { Darwin.close(project) }
            for name in (Self.listDirectoryNames(fd: project) ?? []).prefix(256)
                where name.hasSuffix(".jsonl") && !name.hasPrefix(".") && !name.hasPrefix("agent-") {
                var st = Darwin.stat()
                guard Darwin.fstatat(project, name, &st, AT_SYMLINK_NOFOLLOW) == 0, st.st_mode & S_IFMT == S_IFREG,
                      (-2...60).contains(now.timeIntervalSince1970 - Double(st.st_mtimespec.tv_sec)) else { continue }
                candidates.append((folder, name, st.st_mtimespec.tv_sec))
            }
        }
        var turns: [(String,String,Date,Bool)] = []
        for (folder, name, _) in candidates.sorted(by: { $0.2 > $1.2 }).prefix(8) {
            guard let fd = try? openLocalFile([root,"projects",folder,name]) else { continue }
            defer { Darwin.close(fd) }
            var st = Darwin.stat()
            guard Darwin.fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size > 0 else { continue }
            let count = min(65536, Int(st.st_size))
            let offset = UInt64(st.st_size) - UInt64(count)
            guard let data = Self.preadBounded(fd: fd, offset: offset, maxCount: count),
                  data.count == count else { continue }
            let lines = data.split(separator: 10).dropFirst(offset > 0 ? 1 : 0)
            for line in lines.reversed() {
                guard let row = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      let type = row["type"] as? String else { break }
                if ["file-history-snapshot","summary","last-prompt","queue-operation","token_count"].contains(type) { continue }
                let role = type == "message" ? row["role"] as? String : type
                let status = row["status"] as? String
                let message = row["message"] as? [String: Any]
                guard row["isSidechain"] as? Bool != true, row["isMeta"] as? Bool != true,
                      message?["stop_reason"] as? String == nil,
                      (status.map { ["running","streaming","in_progress"].contains($0) } ?? (role == "user" || type == "progress")),
                      let raw = row["timestamp"] as? String, let stamp = Self.parseFlexibleTimestamp(raw),
                      stamp >= since, (-2...60).contains(now.timeIntervalSince(stamp)) else { break }
                turns.append((name, row["cwd"] as? String ?? "", min(stamp, now), status == nil && role == "user"))
                break
            }
        }
        return turns
    }
}
