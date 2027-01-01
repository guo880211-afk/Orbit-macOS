import Darwin
import Foundation

// Local, opt-in usage exports. Neither source is a task signal. Do not read
// sign-in files, protected App Group containers, config or session transcripts.
extension ProcessAndSessionDetector {
    func providerFeeds(for installed: Set<String>, now: Date) -> [String:[ProviderWindow]] {
        var tools = installed
        if installed.contains("Claude Code") { tools.insert("Claude") }
        var result: [String:[ProviderWindow]] = [:]
        if tools.contains("Claude"),
           let data = feedData([".claude","rate_limits.json"], now: now, maxSize: 16384),
           let status = try? JSONDecoder().decode(ClaudeStatusExport.self, from: data) {
            let windows = status.windows(now: now)
            if !windows.isEmpty { result["Claude"] = windows }
        }
        let sources = ["claude":"Claude", "gemini":"Gemini CLI", "copilot":"GitHub Copilot",
                       "cursor":"Cursor Agent", "kimi":"Kimi CLI", "opencode":"OpenCode",
                       "qwencloud":"Qwen CLI"]
        let requested = sources.filter { tools.contains($0.value) && result[$0.value] == nil }
        guard !requested.isEmpty,
              let data = feedData(["Library","Application Support","CodexBar","CLIUsageCache","usage.json"],
                                  now: now, maxSize: 262144, privateFile: true) else { return result }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let cache = try? decoder.decode(SharedUsageExport.self, from: data) else { return result }
        for (provider,name) in requested {
            let entries = cache.entries.filter { $0.provider == provider }
            guard entries.count == 1, let entry = entries.first else { continue }
            let windows = entry.windows(now: now)
            if !windows.isEmpty { result[name] = windows }
        }
        return result
    }

    private func feedData(_ path: [String], now: Date, maxSize: Int, privateFile: Bool = false) -> Data? {
        guard let fd = try? openLocalFile(path) else { return nil }
        defer { Darwin.close(fd) }
        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
              st.st_uid == geteuid(), st.st_nlink == 1, st.st_mode & 0o022 == 0,
              !privateFile || st.st_mode & 0o7777 == 0o600,
              (1...maxSize).contains(Int(st.st_size)),
              (-2...601).contains(now.timeIntervalSince1970 - Double(st.st_mtimespec.tv_sec)),
              let data = Self.preadBounded(fd: fd, offset: 0, maxCount: Int(st.st_size)),
              data.count == st.st_size else { return nil }
        return data
    }
}

// Claude Code statusLine rate_limits exported with saved_at (Pilotage format).
private struct ClaudeStatusExport: Decodable {
    struct Limit: Decodable {
        let used_percentage: Double
        let resets_at: Double?
    }
    let saved_at: Double
    let five_hour: Limit?
    let seven_day: Limit?

    func windows(now: Date) -> [ProviderWindow] {
        let sample = Date(timeIntervalSince1970: saved_at)
        guard (0...600).contains(now.timeIntervalSince(sample)) else { return [] }
        return [(seven_day,10080,"周"),(five_hour,300,"5小时")].compactMap { limit, minutes, label in
            guard let limit, (0...100).contains(limit.used_percentage) else { return nil }
            let reset = limit.resets_at.map(Date.init(timeIntervalSince1970:))
            if let reset, reset <= now || reset.timeIntervalSince(sample) > Double(minutes*60 + 60) { return nil }
            let window = QuotaWindow(minutes: minutes, remainingPercent: Int((100 - limit.used_percentage).rounded()),
                                     resetsAt: reset)
            return ProviderWindow(label: label, window: window, sampledAt: sample)
        }
    }
}

// CodexBarCore/CLIUsageCache.swift. This export exists only when its owner
// enabled CLI sharing. Read the numeric fields only, never display file strings.
private struct SharedUsageExport: Decodable {
    let entries: [Entry]

    struct Limit: Decodable {
        let usedPercent: Double
        let windowMinutes: Int?
        let resetsAt: Date?
        let isSyntheticPlaceholder: Bool?
    }

    struct Named: Decodable {
        let id: String
        let window: Limit
        let usageKnown: Bool?
        let isBlockedByWeeklyLimit: Bool?
    }

    struct Usage: Decodable {
        let updatedAt: Date
        let primary: Limit?
        let secondary: Limit?
        let tertiary: Limit?
        let extraRateWindows: [Named]?
    }

    struct Entry: Decodable {
        let provider: String
        let usage: Usage

        func windows(now: Date) -> [ProviderWindow] {
            let sample = usage.updatedAt
            guard (0...600).contains(now.timeIntervalSince(sample)) else { return [] }
            var windows: [ProviderWindow] = []
            func add(_ limit: Limit?, _ name: String, known: Bool = true) {
                guard let limit, limit.isSyntheticPlaceholder != true, (0...100).contains(limit.usedPercent),
                      known || limit.resetsAt != nil else { return }
                let minutes = limit.windowMinutes ?? 0
                guard (0...527040).contains(minutes) else { return }
                if let reset = limit.resetsAt {
                    guard reset > now, reset.timeIntervalSince(sample) <= 366 * 86400 else { return }
                } else if minutes > 0, sample.addingTimeInterval(TimeInterval(minutes*60)) <= now {
                    return
                }
                let unit: String
                switch minutes {
                case 0: unit = ""
                case 1440: unit = "日"
                case 10080: unit = "周"
                case 43200: unit = "30天"
                case _ where minutes.isMultiple(of: 1440): unit = "\(minutes/1440)天"
                case _ where minutes.isMultiple(of: 60): unit = "\(minutes/60)小时"
                default: unit = "\(minutes)分钟"
                }
                let parts = [name,unit].filter { !$0.isEmpty }
                var label = parts.isEmpty ? "额度" : parts.joined(separator: " · ")
                if windows.contains(where: { $0.label == label }) { label += " \(windows.count+1)" }
                let window = QuotaWindow(minutes: minutes, remainingPercent: known ? Int((100-limit.usedPercent).rounded()) : nil,
                                         resetsAt: limit.resetsAt)
                windows.append(ProviderWindow(label: label, window: window, sampledAt: sample))
            }
            let names: [String]
            switch provider {
            case "gemini": names = ["Pro","Flash","Flash Lite"]
            case "copilot": names = ["Premium","Chat",""]
            default: names = ["","",""]
            }
            add(usage.primary, names[0])
            add(usage.secondary, names[1])
            add(usage.tertiary, names[2])
            for extra in (usage.extraRateWindows ?? []).prefix(8) {
                // The OpenCode renewal row is a date marker, never a percentage.
                if provider == "opencode" && extra.id == "renewal" { continue }
                let name = provider == "kimi" && extra.id == "kimi-code-7d" ? "Code" : "附加"
                add(extra.window, name, known: extra.usageKnown != false && extra.isBlockedByWeeklyLimit != true)
            }
            return windows
        }
    }
}
