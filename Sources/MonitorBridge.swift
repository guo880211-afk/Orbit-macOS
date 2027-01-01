import AppKit
import Security

// This app never asks for Accessibility. Only a separately installed, pinned monitor
// can supply a sample. The board cannot send target names, PIDs or access requests.
enum MonitorBridge {
    private static let appURL = URL(fileURLWithPath: MonitorReport.path, isDirectory: true)
    private static let pinned: SecRequirement? = {
        guard let url = Bundle.main.url(forResource: "Monitor", withExtension: "cdhash"),
              let hash = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
              hash.range(of: #"^[0-9a-f]{40}$"#, options: .regularExpression) != nil else { return nil }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString("cdhash H\"\(hash)\"" as CFString, [], &requirement) == errSecSuccess else { return nil }
        return requirement
    }()

    private static func verified() -> Bool {
        var code: SecStaticCode?
        guard let pinned, SecStaticCodeCreateWithPath(appURL as CFURL, [], &code) == errSecSuccess,
              let code else { return false }
        return SecStaticCodeCheckValidity(code, [], pinned) == errSecSuccess
    }

    static func read(now: Date) -> MonitorReport? {
        guard let pinned, let app = running, !app.isTerminated else { return nil }
        var guest: SecCode?
        let attrs = [kSecGuestAttributePid as String: app.processIdentifier] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attrs, [], &guest) == errSecSuccess,
              let guest, SecCodeCheckValidity(guest, [], pinned) == errSecSuccess,
              let data = MonitorChannel().read() else { return nil }
        return MonitorReport.decode(data, now: now, monitorPID: app.processIdentifier)
    }

    private static var running: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: MonitorReport.bundleID).first {
            !$0.isTerminated && $0.bundleURL?.path == MonitorReport.path &&
                $0.executableURL?.path == MonitorReport.path + "/Contents/MacOS/OrbitMonitor"
        }
    }

    @MainActor private static var lastAttempt = Date.distantPast
    @MainActor static func ensureRunning() {
        guard #available(macOS 27.3, *), Date().timeIntervalSince(lastAttempt) >= 15, running == nil else { return }
        lastAttempt = Date()
        launch(background: true)
    }

    @MainActor static func openSettings(for name: String, state: GrokBotState) {
        if state == .needsAccess || state == .disabled {
            let alert = NSAlert()
            alert.messageText = "只允许星轨监测读取 \(name)"
            alert.informativeText = """
            先在「星轨监测」点「仅授权 \(name)…」。若未弹窗，在系统设置 → 隐私与安全 → 系统与 App 保护覆盖中操作。

            1. 外层「＋」的最近请求中选「星轨监测 Orbit Monitor」。
            2. 点「选取 App」。确认窗口标题为「星轨监测」，再点内层「＋」添加 \(name) 并完成。

            请勿直接在外层添加 \(name)，也不要选「覆盖系统保护」。
            """
            alert.addButton(withTitle: "打开星轨监测")
            alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        launch(background: false)
    }

    @MainActor private static func launch(background: Bool) {
        guard verified() else {
            if !background {
                let alert = NSAlert()
                alert.messageText = "未找到匹配的星轨监测"
                alert.informativeText = "请恢复原版「星轨监测 Orbit Monitor」到应用程序文件夹。星轨无需整机授权。"
                alert.runModal()
            }
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = !background
        config.createsNewApplicationInstance = false
        if background { config.arguments = ["--background"] }
        NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, error in
            if let error, !background {
                DispatchQueue.main.async { NSAlert(error: error).runModal() }
            }
        }
    }
}
