import AppKit
import SwiftUI

@main
enum MonitorMain {
    @MainActor static func main() {
        guard Bundle.main.bundleIdentifier == MonitorReport.bundleID,
              Bundle.main.bundleURL.path == MonitorReport.path else { return }
        let application = NSApplication.shared
        let controller = MonitorController()
        application.setActivationPolicy(.accessory)
        application.delegate = controller
        withExtendedLifetime(controller) { application.run() }
    }
}

@MainActor
final class MonitorController: NSObject, NSApplicationDelegate, ObservableObject {
    typealias Entry = MonitorReport.Entry
    @Published private(set) var rows: [Entry] = []
    @Published private(set) var failed = false
    private var panel: NSWindow?
    private var timer: Timer?
    private var disconnected: Date?
    private let channel = MonitorChannel()
    private var reading = false
    private var generation = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !CommandLine.arguments.contains("--background") { show() }
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }

    private func show() {
        if panel == nil {
            let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 500, height: 230),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.title = "星轨监测"
            window.contentView = NSHostingView(rootView: AccessPanel(controller: self))
            window.center()
            panel = window
        }
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        channel.clear()
    }

    private func enabled(_ name: String) -> Bool {
        UserDefaults.standard.object(forKey: "enabled." + name) as? Bool ?? (name == "Grok Bot")
    }

    func set(_ row: Entry, enabled: Bool) {
        guard rows.contains(where: { $0.name == row.name && $0.pid == row.pid }) else { return }
        generation += 1
        channel.clear()
        UserDefaults.standard.set(enabled, forKey: "enabled." + row.name)
        if enabled { ScopedAccess.request(name: row.name, pid: row.pid) }
        poll()
    }

    private func poll() {
        guard !reading else { return }
        let board = NSRunningApplication.runningApplications(withBundleIdentifier: "com.yuan.AIStatusMiniBoard")
            .contains { !$0.isTerminated && $0.bundleURL?.path == MonitorReport.boardPath }
        if !board && panel?.isVisible != true {
            if disconnected == nil { disconnected = Date() }
            channel.clear()
            if let disconnected, Date().timeIntervalSince(disconnected) > 10 { NSApp.terminate(nil) }
            return
        }
        disconnected = nil
        let apps = NSWorkspace.shared.runningApplications
        let targets: [(String, Int32, Bool)] = MonitorReport.apps.compactMap { name in
            guard let app = apps.first(where: { app in
                guard let file = app.bundleURL?.lastPathComponent,
                      (file == name + ".app" || (name == "WorkBuddy" && file == "WorkBuddy AI.app")),
                      let id = app.bundleIdentifier else { return false }
                return !ScopedAccess.teams(name: name, file: file, id: id).isEmpty
            }) else { return nil }
            return (name, app.processIdentifier, enabled(name))
        }
        let current = generation
        let start = Date()
        reading = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let results: [Entry] = targets.map { name, pid, enabled in
                let sample: CloudSample
                if enabled {
                    sample = ScopedAccess.read(name: name, pid: pid)
                } else {
                    sample = CloudSample(state: ScopedAccess.verifiedID(name: name, pid: pid) == nil ? .unsupported : .disabled)
                }
                return Entry(name: name, pid: pid, sample: sample)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.reading = false
                guard self.generation == current else { self.poll(); return }
                let report = MonitorReport(monitorPID: getpid(), sampledAt: start, entries: results)
                self.rows = results
                do {
                    try self.channel.write(JSONEncoder().encode(report))
                    self.failed = false
                } catch {
                    self.channel.clear()
                    self.failed = true
                }
            }
        }
    }
}

private struct AccessPanel: View {
    @ObservedObject var controller: MonitorController
    private func summary(_ state: GrokBotState) -> String {
        switch state {
        case .working(let n): return "\(n) 项运行中"
        case .idle: return "已连接 · 列表空闲"
        case .disabled: return "未开启"
        case .needsAccess: return "等待单项授权"
        case .unsupported: return "系统或应用身份不支持"
        case .excessAccess: return "已暂停，请撤销整机权限"
        default: return "未读到状态，请展开任务列表"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("单应用监测", systemImage: "lock.shield")
                .font(.title2.weight(.semibold))
            Text("只选当前要监测的 App。若系统要求控制整台 Mac，请取消。")
                .foregroundStyle(.secondary)
            Divider()
            if controller.rows.isEmpty {
                Text("请先打开要监测的应用。").foregroundStyle(.secondary)
            }
            ForEach(controller.rows, id: \.name) { row in
                HStack(spacing: 12) {
                    if let icon = NSRunningApplication(processIdentifier: row.pid)?.icon {
                        Image(nsImage: icon).resizable().frame(width: 34, height: 34)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.name).fontWeight(.medium)
                        Text(summary(row.sample.state)).foregroundStyle(.secondary).font(.callout)
                    }
                    Spacer()
                    if row.sample.state == .disabled || row.sample.state == .needsAccess {
                        Button("仅授权 \(row.name)…") { controller.set(row, enabled: true) }
                            .buttonStyle(.borderedProminent)
                    }
                    if row.sample.state != .disabled && row.sample.state != .unsupported {
                        Button("停用") { controller.set(row, enabled: false) }
                    }
                }
            }
            Divider()
            if controller.failed {
                Text("状态写入失败，请检查星轨监测的数据目录。").foregroundStyle(.orange)
            }
            Text("系统权限允许操作所选 App。星轨监测仅读取任务列表状态和可见用量，向星轨传递汇总结果。停用会停止读取，撤销授权请到系统设置。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(22).frame(width: 506, alignment: .leading).fixedSize(horizontal: false, vertical: true)
    }
}
