import Foundation
import ServiceManagement

/// Manages "开机自启" via macOS `~/Library/LaunchAgents` plist (reliable for both signed and local ad-hoc `.app` bundles),
/// while also querying `SMAppService.mainApp` status when applicable.
enum LaunchAtLoginManager {
    static let label = "com.yuan.AIStatusMiniBoard"

    private static var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(label).plist", isDirectory: false)
    }

    static var isEnabled: Bool {
        if FileManager.default.fileExists(atPath: launchAgentURL.path) {
            return true
        }
        if #available(macOS 13.0, *) {
            return SMAppService.mainApp.status == .enabled
        }
        return false
    }

    @discardableResult
    static func setEnabled(_ enabled: Bool) -> Result<Void, Error> {
        let fm = FileManager.default
        let plistURL = launchAgentURL

        if enabled {
            // Prefer installed /Applications path if available, otherwise current bundle executable path
            let installedExec = "/Applications/星轨 Orbit.app/Contents/MacOS/AIStatusMiniBoard"
            let currentExec = Bundle.main.executablePath ?? installedExec
            let targetExec = fm.isExecutableFile(atPath: installedExec) ? installedExec : currentExec

            let agentsDir = plistURL.deletingLastPathComponent()
            do {
                try fm.createDirectory(at: agentsDir, withIntermediateDirectories: true)
                let plistDict: [String: Any] = [
                    "Label": label,
                    "ProgramArguments": [targetExec],
                    "RunAtLoad": true,
                    "KeepAlive": false,
                    "ProcessType": "Interactive"
                ]
                let data = try PropertyListSerialization.data(
                    fromPropertyList: plistDict,
                    format: .xml,
                    options: 0
                )
                try data.write(to: plistURL, options: .atomic)
                return .success(())
            } catch {
                return .failure(error)
            }
        } else {
            do {
                if fm.fileExists(atPath: plistURL.path) {
                    try fm.removeItem(at: plistURL)
                }
                if #available(macOS 13.0, *), SMAppService.mainApp.status == .enabled {
                    try? SMAppService.mainApp.unregister()
                }
                return .success(())
            } catch {
                return .failure(error)
            }
        }
    }
}
