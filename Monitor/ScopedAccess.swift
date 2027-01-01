import AppKit
import ApplicationServices
import Security

enum ScopedAccess {
    // The two AX readers can only receive a target created here after the policy check.
    struct Target {
        let name: String
        let pid: Int32
        fileprivate init(name: String, pid: Int32) { self.name = name; self.pid = pid }
    }

    static func teams(name: String, file: String, id: String) -> [String] {
        switch (name, file, id) {
        case ("Grok Bot", "Grok Bot.app", "com.anysphere.sand"):
            return ["DCNK4UB866"]
        case ("WorkBuddy", "WorkBuddy.app", "com.tencent.workbuddy.mac"),
             ("WorkBuddy", "WorkBuddy.app", "com.workbuddy.workbuddy"),
             ("WorkBuddy", "WorkBuddy AI.app", "com.workbuddy.workbuddy-ai"):
            return ["FN2V63AD2J"]
        case ("Claude", "Claude.app", "com.anthropic.claudefordesktop"):
            return ["Q6L2SF6YDW"]
        case ("Gemini", "Gemini.app", "com.google.GeminiMacOS"):
            return ["EQHXZ8M8AV"]
        case ("Cursor", "Cursor.app", "com.todesktop.230313mzl4w4u92"):
            return ["VDXQ22DGB9", "DCNK4UB866"]
        default:
            return []
        }
    }

    // AX is scoped by bundle ID, not PID. Reject a second install, including Grok Build
    // versions whose ID, executable and signing team are indistinguishable from Cursor.
    static func unique(_ url: URL, among candidates: [URL]) -> Bool {
        let path = url.resolvingSymlinksInPath().path
        return candidates.allSatisfy { $0.resolvingSymlinksInPath().path == path }
    }

    static func verifiedID(name: String, pid: Int32) -> String? {
        guard pid > 0, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
              let url = app.bundleURL?.resolvingSymlinksInPath(), let id = app.bundleIdentifier,
              let exe = app.executableURL?.resolvingSymlinksInPath(),
              !url.path.contains("/.Trash/"), !url.path.contains("/.Trashes/"),
              exe.deletingLastPathComponent().path == url.path + "/Contents/MacOS",
              let bundle = Bundle(url: url), bundle.bundleIdentifier == id,
              bundle.executableURL?.resolvingSymlinksInPath().path == exe.path else { return nil }
        let signers = teams(name: name, file: url.lastPathComponent, id: id)
        guard !signers.isEmpty else { return nil }

        var candidates = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id)
        candidates += NSRunningApplication.runningApplications(withBundleIdentifier: id).compactMap(\.bundleURL)
        if name == "Cursor" {
            for dir in ["/Applications", NSHomeDirectory() + "/Applications"] {
                let build = URL(fileURLWithPath: dir + "/Grok Build.app")
                if Bundle(url: build)?.bundleIdentifier == id { candidates.append(build) }
            }
        }
        guard unique(url, among: candidates) else { return nil }

        // Verify the running process, not just the Info.plist at its advertised path.
        let teamsRule = signers.map { "certificate leaf[subject.OU] = \"\($0)\"" }.joined(separator: " or ")
        let rule = "anchor apple generic and identifier \"\(id)\" and (\(teamsRule))"
        var requirement: SecRequirement?
        var code: SecCode?
        let attrs = [kSecGuestAttributePid as String: pid] as CFDictionary
        guard SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let requirement,
              SecCodeCopyGuestWithAttributes(nil, attrs, [], &code) == errSecSuccess, let code,
              SecCodeCheckValidity(code, [], requirement) == errSecSuccess, !app.isTerminated else { return nil }
        return id
    }

    enum Decision: Equatable {
        case blocked(GrokBotState), missing(String), allowed(String)
        var refusal: GrokBotState? {
            switch self {
            case .blocked(let state): return state
            case .missing: return .needsAccess
            case .allowed: return nil
            }
        }
    }

    static func decide(supported: Bool, global: () -> Bool, identity: () -> String?,
                       allowed: (String) -> Bool) -> Decision {
        guard supported else { return .blocked(.unsupported) }
        guard !global() else { return .blocked(.excessAccess) }
        guard let id = identity() else { return .blocked(.unavailable) }
        return allowed(id) ? .allowed(id) : .missing(id)
    }

    private static func decision(name: String, pid: Int32) -> Decision {
        guard #available(macOS 27.3, *) else { return .blocked(.unsupported) }
        return decide(supported: true, global: {
            let options: [String: Any] = [
                kAXTrustedCheckOptionTargetBundleIdentifier as String: kAXTrustedCheckTargetAllApplications,
                kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: false
            ]
            return AXIsProcessTrustedWithOptions(options as CFDictionary)
        }, identity: { verifiedID(name: name, pid: pid) }, allowed: { id in
            targeted(id, prompt: false)
        })
    }

    @available(macOS 27.3, *)
    private static func targeted(_ id: String, prompt: Bool) -> Bool {
        guard !id.isEmpty, id != kAXTrustedCheckTargetAllApplications as String else { return false }
        let options: [String: Any] = [
            kAXTrustedCheckOptionTargetBundleIdentifier as String: id,
            kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt
        ]
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    @MainActor static func request(name: String, pid: Int32) {
        guard #available(macOS 27.3, *), case .missing(let id) = decision(name: name, pid: pid) else { return }
        _ = targeted(id, prompt: true)
    }

    static func sample(decision: () -> Decision, collect: () -> CloudSample) -> CloudSample {
        let initial = decision()
        if let state = initial.refusal { return CloudSample(state: state) }
        let sample = collect()
        // Discard the entire sample, including quotas, on revocation, broadening or PID reuse.
        let final = decision()
        return initial == final ? sample : CloudSample(state: final.refusal ?? .unavailable)
    }

    static func read(name: String, pid: Int32) -> CloudSample {
        sample(decision: { decision(name: name, pid: pid) }, collect: {
            let target = Target(name: name, pid: pid)
            if name == "Grok Bot" { return CloudSample(state: GrokBotState.readAuthorized(target)) }
            return CloudReader.readAuthorized(target)
        })
    }
}
