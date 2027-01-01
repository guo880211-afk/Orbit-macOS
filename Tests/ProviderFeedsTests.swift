import Foundation

enum ProviderFeedsTests {
    struct Failure: Error { let name: String }

    static func run() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("orbit-feeds-" + UUID().uuidString)
        let claude = home.appendingPathComponent(".claude/rate_limits.json")
        let cache = home.appendingPathComponent("Library/Application Support/CodexBar/CLIUsageCache/usage.json")
        defer { try? fm.removeItem(at: home) }
        let detector = ProcessAndSessionDetector(homeDir: home.path)
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let stamp = Int(now.timeIntervalSince1970)
        func write(_ file: URL, _ value: String) throws {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(value.utf8).write(to: file, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        var checks = 0
        func check(_ ok: Bool, _ name: String) throws {
            guard ok else { throw Failure(name: name) }
            checks += 1
        }
        func read(_ tools: Set<String>, after: TimeInterval = 0) -> [String:[ProviderWindow]] {
            detector.providerFeeds(for: tools, now: now.addingTimeInterval(after))
        }
        let status = """
        {"saved_at":\(stamp),"five_hour":{"used_percentage":100,"resets_at":\(stamp+90)},
         "seven_day":{"used_percentage":30.1,"resets_at":\(stamp+1800)}}
        """
        try write(claude, status)
        let windows = read(["Claude Code"])["Claude"] ?? []
        try check(windows.map { $0.window.remainingPercent } == [70, 0], "Claude status line subtracts usage")
        try check(windows.map { $0.window.minutes } == [10080,300], "Claude independent windows")
        try check(windows.first?.window.resetsAt == now.addingTimeInterval(1800), "Unix seconds")
        try check(read([]).isEmpty, "no installed tool")
        try check(read(["Claude"], after: 90)["Claude"]?.count == 1, "remove reset window")
        try check(read(["Claude"], after: 601).isEmpty, "remove stale cache")
        try write(claude, status.replacingOccurrences(of: "30.1", with: "true"))
        try check(read(["Claude"]).isEmpty, "Boolean is not a percent")
        try write(claude, status.replacingOccurrences(of: String(stamp+90), with: String((stamp+90)*1000)))
        try check(read(["Claude"])["Claude"]?.count == 1, "reject millisecond date")
        try write(claude, status.replacingOccurrences(of: String(stamp), with: String(stamp+90)))
        try check(read(["Claude"]).isEmpty, "future sample")
        try write(claude, status)
        let iso = ISO8601DateFormatter()
        let sampled = iso.string(from: now.addingTimeInterval(-5))
        let reset = iso.string(from: now.addingTimeInterval(150))
        let gemini = """
        {"provider":"gemini","usage":{"updatedAt":"\(sampled)",
          "primary":{"usedPercent":25,"windowMinutes":1440,"resetsAt":"\(reset)"},
          "secondary":{"usedPercent":50,"windowMinutes":1440},
          "tertiary":{"usedPercent":21,"windowMinutes":1440,"isSyntheticPlaceholder":true}}}
        """
        let usage = """
        {"entries":[\(gemini),
          {"provider":"claude","usage":{"updatedAt":"\(sampled)","primary":{"usedPercent":20,"windowMinutes":300}}},
          {"provider":"copilot","usage":{"updatedAt":"\(sampled)","primary":{"usedPercent":30,"resetsAt":"\(reset)"}}},
          {"provider":"cursor","usage":{"updatedAt":"\(sampled)",
             "primary":{"usedPercent":100,"windowMinutes":10080},"secondary":{"usedPercent":-1,"windowMinutes":300},
             "extraRateWindows":[{"id":"x","title":"unknown","usageKnown":false,"window":{"usedPercent":100,"windowMinutes":300}},
             {"id":"y","title":"known","window":{"usedPercent":25,"windowMinutes":300}}]}},
          {"provider":"workbuddy","usage":{"updatedAt":"\(sampled)","primary":{"usedPercent":25,"windowMinutes":1440}}}
        ]}
        """
        try write(cache, usage)
        let results = read(["Gemini CLI","Claude","GitHub Copilot","Cursor Agent","WorkBuddy"])
        try check(results["Gemini CLI"]?.map { $0.window.remainingPercent } == [75,50], "Gemini model pools")
        try check(results["Gemini CLI"]?.map { $0.label } == ["Pro · 日","Flash · 日"], "Gemini names")
        try check(results["GitHub Copilot"]?.first?.window.minutes == 0, "no invented weekly duration")
        try check(results["GitHub Copilot"]?.first?.window.resetsAt == now.addingTimeInterval(150), "ISO time")
        try check(results["Claude"] == windows, "never combine two account sources")
        try check(results["Cursor Agent"]?.map { $0.window.remainingPercent } == [0,75], "reject placeholders")
        try check(results["WorkBuddy"] == nil, "no invented provider schema")
        try check(read(["Gemini CLI"]).count == 1, "no stale installs")
        try check(read(["GitHub Copilot"], after: 150).isEmpty, "expired ISO reset")
        try check(read(["Gemini CLI"], after: 596).isEmpty, "per-provider stale time")
        try write(cache, "{\"entries\":[\(gemini),\(gemini)]}")
        try check(read(["Gemini CLI"]).isEmpty, "ambiguous provider cache")
        try write(cache, usage)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: cache.path)
        try check(read(["Gemini CLI"]).isEmpty, "insecure mode")
        let copy = home.appendingPathComponent("sample")
        try fm.moveItem(at: claude, to: copy)
        try fm.createSymbolicLink(at: claude, withDestinationURL: copy)
        try check(read(["Claude"]).isEmpty, "untrusted symlink")
        try fm.removeItem(at: claude)
        try write(claude, status + String(repeating: " ", count: 16384))
        try check(read(["Claude"]).isEmpty, "oversized export")
        try write(cache, usage)
        try check(read(["Claude Code"])["Claude"]?.first?.window.remainingPercent == 80, "Claude cache fallback")
        try check(read(["GitHub Copilot"])["GitHub Copilot"]?.first?.window.remainingPercent == 70, "Copilot usage")
        try write(cache, usage.replacingOccurrences(of: "\"usedPercent\":25", with: "\"usedPercent\":false"))
        try check(read(["Gemini CLI"]).isEmpty, "Boolean is not cached usage")
        let extra = """
        {"entries":[{"provider":"kimi","usage":{"updatedAt":"\(sampled)",
          "extraRateWindows":[{"id":"kimi-code-7d","usageKnown":false,
          "window":{"windowMinutes":10080,"usedPercent":100,"resetsAt":"\(reset)"}}]}},
          {"provider":"opencode","usage":{"updatedAt":"\(sampled)",
          "extraRateWindows":[{"id":"renewal","window":{"usedPercent":0,"resetsAt":"\(reset)"}}]}}]}
        """
        try write(cache, extra)
        let limit = read(["Kimi CLI"])["Kimi CLI"]?.first
        try check(limit?.window.remainingPercent == nil && limit?.window.resetsAt != nil, "reset-only lane")
        try check(read(["OpenCode"]).isEmpty, "renewal is not a 100% allowance")
        try write(cache, usage.replacingOccurrences(of: "1440", with: "9223372036854775807"))
        try check(read(["Gemini CLI"]).isEmpty, "oversized duration")
        try write(cache, usage.replacingOccurrences(of: sampled, with: reset))
        try check(read(["Gemini CLI"]).isEmpty, "reject future snapshot")
        print("Provider feed checks", checks)
    }
}
