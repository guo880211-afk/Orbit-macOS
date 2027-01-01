import AppKit
import SwiftUI

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let viewModel = MonitorViewModel()
    private var panel: FloatingStatusPanel?
    private var statusItem: NSStatusItem?
    private lazy var menuQuotaPanel = MenuQuotaPanel { [weak self] in
        self?.viewModel.isCollapsedToMenuBar = false
    }
    private var presentationObservation: NSKeyValueObservation?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        setupFloatingPanel()
        setupStatusBarItem()
        bindViewModel()
        NotificationCenter.default.addObserver(self, selector: #selector(layoutMenuQuota),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(layoutMenuQuota),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        presentationObservation = NSApp.observe(\.currentSystemPresentationOptions, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.layoutMenuQuota() }
        }
        viewModel.start()
        syncPanelVisibility()
        updateStatusBarIcon()
    }

    func applicationWillTerminate(_ notification: Notification) {
        viewModel.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if viewModel.isCollapsedToMenuBar {
            viewModel.isCollapsedToMenuBar = false
        } else {
            panel?.orderFrontRegardless()
        }
        return true
    }

    // MARK: - Setup

    private func setupFloatingPanel() {
        let initialHeight = viewModel.preferredPanelHeight
        let floatingPanel = FloatingStatusPanel(
            initialHeight: initialHeight,
            pinnedOnTop: viewModel.isPinnedOnTop
        )
        let hosting = FirstMouseHostingView(rootView: BoardView(viewModel: viewModel))
        hosting.frame = NSRect(x: 0, y: 0, width: FloatingStatusPanel.defaultWidth, height: initialHeight)
        hosting.autoresizingMask = [.width, .height]
        floatingPanel.contentView = hosting
        self.panel = floatingPanel
    }

    private func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: 22)
        if let button = item.button {
            button.target = self
            button.action = #selector(handleStatusBarClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "星轨 Orbit（左键展开/折叠，右键菜单）"
        }
        self.statusItem = item
    }

    private func bindViewModel() {
        viewModel.onVisibilityOrIndicatorChanged = { [weak self] in
            self?.syncPanelVisibility()
            self?.updateStatusBarIcon()
        }
        viewModel.onMenuQuotaChanged = { [weak self] in self?.layoutMenuQuota() }
        viewModel.onPinChanged = { [weak self] pinned in
            self?.panel?.setPinnedOnTop(pinned)
        }
        viewModel.onPreferredHeightChanged = { [weak self] newHeight in
            self?.panel?.updateHeightAnchoredTop(newHeight, animated: true)
        }
    }

    @objc private func layoutMenuQuota() {
        guard viewModel.isCollapsedToMenuBar, let screen = panel?.screen ?? NSScreen.main else {
            menuQuotaPanel.hide()
            return
        }
        menuQuotaPanel.show(viewModel.menuRows, on: screen)
    }

    private func syncPanelVisibility() {
        guard let panel = panel else { return }
        layoutMenuQuota()
        if viewModel.isCollapsedToMenuBar {
            if panel.isVisible {
                panel.orderOut(nil)
            }
        } else {
            panel.updateHeightAnchoredTop(viewModel.preferredPanelHeight, animated: false)
            if !panel.isVisible {
                panel.orderFrontRegardless()
            }
        }
    }

    // MARK: - Menu Bar Icon Rendering & Actions

    private func updateStatusBarIcon() {
        guard let button = statusItem?.button else { return }
        let indicator = viewModel.currentIndicator
        let dot: NSColor = indicator == .idle ? .secondaryLabelColor : .systemBlue
        button.image = OrbitMark.image(ink: .labelColor, dot: dot)
        button.image?.accessibilityDescription = "星轨 Orbit"

        switch indicator {
        case .running(let n):
            button.toolTip = "星轨 Orbit · \(n) 个任务运行中（左键展开/折叠，右键更多）"
        case .justFinished(let n):
            button.toolTip = "星轨 Orbit · \(n) 个任务刚完成（左键展开/折叠，右键更多）"
        case .idle:
            button.toolTip = "星轨 Orbit · 暂未检测到任务（左键展开/折叠，右键更多）"
        }
    }

    @objc private func handleStatusBarClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            viewModel.isCollapsedToMenuBar.toggle()
            return
        }
        let isRightClick = (event.type == .rightMouseUp) || event.modifierFlags.contains(.control)
        if isRightClick {
            presentStatusMenu(from: sender)
        } else {
            viewModel.isCollapsedToMenuBar.toggle()
        }
    }

    private func presentStatusMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()

        let statusTitle: String = {
            switch viewModel.currentIndicator {
            case .running(let n): return "星轨 Orbit · \(n) 个任务运行中"
            case .justFinished(let n): return "星轨 Orbit · \(n) 个任务刚完成"
            case .idle: return "星轨 Orbit · 暂未检测到任务"
            }
        }()
        let headerItem = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        menu.addItem(headerItem)
        menu.addItem(.separator())

        let toggleTitle = viewModel.isCollapsedToMenuBar ? "展开桌面迷你浮窗" : "缩进顶部菜单栏"
        let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(togglePanelAction), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)

        let pinItem = NSMenuItem(title: "浮窗置顶 (Always on Top)", action: #selector(togglePinAction), keyEquivalent: "")
        pinItem.target = self
        pinItem.state = viewModel.isPinnedOnTop ? .on : .off
        menu.addItem(pinItem)

        let refreshItem = NSMenuItem(title: "刷新任务与额度", action: #selector(refreshNowAction), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        let loginItem = NSMenuItem(title: "开机自动启动", action: #selector(toggleLaunchAtLoginAction), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = LaunchAtLoginManager.isEnabled ? .on : .off
        menu.addItem(loginItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出星轨 Orbit", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
        button.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func togglePanelAction() {
        viewModel.isCollapsedToMenuBar.toggle()
    }

    @objc private func togglePinAction() {
        viewModel.isPinnedOnTop.toggle()
    }

    @objc private func refreshNowAction() {
        viewModel.refreshNow()
    }

    @objc private func toggleLaunchAtLoginAction() {
        let next = !LaunchAtLoginManager.isEnabled
        _ = LaunchAtLoginManager.setEnabled(next)
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }
}

@main
enum AIStatusMiniBoardMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
