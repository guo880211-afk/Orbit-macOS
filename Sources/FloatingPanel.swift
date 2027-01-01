import AppKit
import SwiftUI

/// Shared click/drag threshold. The mini strip never writes the desktop panel's position.
class DraggablePanel: NSPanel {
    private var pendingMouseDown: NSEvent?
    private var isDraggingWindow = false
    private var dragStartMouseScreen: NSPoint = .zero
    private var dragStartWindowOrigin: NSPoint = .zero

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // Use the event's own position. The global pointer can already have moved by
    // the time AppKit delivers a coalesced drag or a fast mouse-up.
    private func screenPoint(_ event: NSEvent) -> NSPoint {
        if let point = event.cgEvent?.location { return NSPoint(x: point.x, y: -point.y) }
        return convertPoint(toScreen: event.locationInWindow)
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            pendingMouseDown = event
            isDraggingWindow = false
            dragStartMouseScreen = screenPoint(event)
            dragStartWindowOrigin = frame.origin

        case .leftMouseDragged, .leftMouseUp:
            guard let down = pendingMouseDown else {
                super.sendEvent(event)
                return
            }
            let point = screenPoint(event)
            let dx = point.x - dragStartMouseScreen.x
            let dy = point.y - dragStartMouseScreen.y
            if isDraggingWindow || hypot(dx, dy) >= 3 {
                isDraggingWindow = true
                let proposed = NSRect(x: dragStartWindowOrigin.x + dx, y: dragStartWindowOrigin.y + dy,
                                      width: frame.width, height: frame.height)
                setFrameOrigin(Self.clampToVisibleScreens(proposed).origin)
            }
            guard event.type == .leftMouseUp else { return }
            pendingMouseDown = nil
            if isDraggingWindow {
                isDraggingWindow = false
                finishedDragging()
            } else {
                super.sendEvent(down)
                super.sendEvent(event)
            }
        default:
            super.sendEvent(event)
        }
    }

    func finishedDragging() {}

    static func clampToVisibleScreens(_ rect: NSRect) -> NSRect {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return rect }

        // Pick screen intersecting rect center, or main screen
        let center = NSPoint(x: rect.midX, y: rect.midY)
        let targetScreen = screens.first(where: { $0.visibleFrame.contains(center) })
            ?? NSScreen.main
            ?? screens[0]
        let vf = targetScreen.visibleFrame

        var out = rect
        out.origin.x = min(max(out.origin.x, vf.minX + 6), vf.maxX - out.width - 6)
        out.origin.y = min(max(out.origin.y, vf.minY + 6), vf.maxY - out.height - 6)
        return out
    }
}

/// Lightweight, non-focus-stealing translucent floating HUD panel.
final class FloatingStatusPanel: DraggablePanel {
    private static let originXKey = "AIStatusMiniBoard.frameOriginX"
    private static let originYKey = "AIStatusMiniBoard.frameTopY"
    static let defaultWidth: CGFloat = 326

    private var preferredTop: CGFloat?

    init(initialHeight: CGFloat, pinnedOnTop: Bool) {
        let initialRect = NSRect(x: 0, y: 0, width: Self.defaultWidth, height: initialHeight)
        super.init(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = pinnedOnTop ? .floating : .normal
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        // Handled explicitly in `sendEvent` so buttons, rows, and scroll views never block dragging
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow

        restoreOrPlaceInitialPosition(height: initialHeight)

        preferredTop = frame.maxY
    }

    override func finishedDragging() {
        preferredTop = frame.maxY
        persistPosition()
    }

    func setPinnedOnTop(_ pinned: Bool) {
        isFloatingPanel = pinned
        level = pinned ? .floating : .normal
    }

    /// Resizes panel height while keeping the top edge fixed on screen so rows grow downward naturally.
    func updateHeightAnchoredTop(_ newHeight: CGFloat, animated: Bool = false) {
        let bounds = screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? frame
        let height = min(max(68, newHeight), bounds.height - 12)
        // Grow upward only if the saved top would clip the controls at the bottom edge.
        let topY = min(bounds.maxY - 6, max(preferredTop ?? frame.maxY, bounds.minY + height + 6))
        let next = NSRect(x: frame.minX, y: topY - height, width: Self.defaultWidth, height: height)
        guard frame != next else { return }
        setFrame(next, display: true, animate: animated && isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    private func restoreOrPlaceInitialPosition(height: CGFloat) {
        let defaults = UserDefaults.standard
        let screenFrame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let rect: NSRect
        if defaults.object(forKey: Self.originXKey) != nil && defaults.object(forKey: Self.originYKey) != nil {
            let savedX = CGFloat(defaults.double(forKey: Self.originXKey))
            let savedTopY = CGFloat(defaults.double(forKey: Self.originYKey))
            rect = NSRect(
                x: savedX,
                y: savedTopY - height,
                width: Self.defaultWidth,
                height: height
            )
        } else {
            // Default to top-right corner with clean 18pt margin below menu bar
            let margin: CGFloat = 18
            rect = NSRect(
                x: screenFrame.maxX - Self.defaultWidth - margin,
                y: screenFrame.maxY - height - margin,
                width: Self.defaultWidth,
                height: height
            )
        }
        setFrame(Self.clampToVisibleScreens(rect), display: false)
    }

    private func persistPosition() {
        let defaults = UserDefaults.standard
        defaults.set(Double(frame.origin.x), forKey: Self.originXKey)
        defaults.set(Double(frame.maxY), forKey: Self.originYKey)
    }
}

/// A non-activating strip is separate from the system status item, whose position macOS owns.
final class MenuQuotaPanel: DraggablePanel {
    private var movedByUser = false
    private var displayed: [WeeklyQuota]?
    private var lastDock: NSRect?
    private let restore: () -> Void

    init(restore: @escaping () -> Void) {
        self.restore = restore
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isOpaque = false
        hasShadow = false
        backgroundColor = .clear
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        animationBehavior = .none
        isMovableByWindowBackground = false
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override func finishedDragging() { movedByUser = true }

    func hide() {
        if isVisible { orderOut(nil) }
        // Release the animated badges when the desktop window takes over.
        if displayed != nil {
            contentView = nil
            displayed = nil
        }
        movedByUser = false
    }

    func show(_ rows: [WeeklyQuota], on screen: NSScreen) {
        guard NSMenu.menuBarVisible(), !NSApp.currentSystemPresentationOptions.contains(.hideMenuBar),
              !NSApp.currentSystemPresentationOptions.contains(.autoHideMenuBar) else {
            hide()
            return
        }
        // A stable hit area even when a service is refreshing or a percentage changes by a digit.
        let width = MenuStripLayout.width(for: rows)
        let area = screen.auxiliaryTopLeftArea
        let dock = MenuStripLayout.frame(in: area, width: width)
            ?? NSRect(x: floor(screen.visibleFrame.midX - width / 2), y: screen.visibleFrame.maxY - 32,
                      width: width, height: 26)
        if !movedByUser || lastDock?.origin.y != dock.origin.y {
            if frame != dock { setFrame(dock, display: false) }
        } else if frame.width != width {
            setFrame(Self.clampToVisibleScreens(NSRect(origin: frame.origin, size: dock.size)), display: false)
        }
        lastDock = dock
        if rows != displayed {
            displayed = rows
            // Replace the strip on a data change. Reusing a pulsing view can animate its
            // position across a percentage while placeholder labels change width.
            let view = FirstMouseHostingView(rootView: MenuBalances(rows: rows, restore: restore))
            view.frame = NSRect(origin: .zero, size: frame.size)
            view.autoresizingMask = [.width, .height]
            contentView = view
        }
        if !isVisible { orderFrontRegardless() }
    }
}

private struct MenuBalances: View {
    let rows: [WeeklyQuota]
    let restore: () -> Void

    var body: some View {
        Button(action: restore) {
            Group {
                if rows.isEmpty {
                    HStack(spacing: 5) {
                        Image(nsImage: OrbitMark.image(ink: .white, dot: .systemBlue))
                        Text("星轨").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    }
                } else {
                    WeeklyStrip(rows: rows, inMenu: true)
                }
            }
            .padding(.horizontal, 7)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black.opacity(0.54), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("展开星轨浮窗，" + rows.map(\.hint).joined(separator: "，"))
        .help((rows.map(\.hint) + ["点击展开星轨，按住拖动"]).joined(separator: "\n"))
    }
}
