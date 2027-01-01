import SwiftUI
import AppKit

/// Backing NSVisualEffectView for crisp native macOS vibrancy + rounded corners.
struct VisualEffectCardBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = 14
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.state = .active
    }
}

struct BoardView: View {
    @ObservedObject var viewModel: MonitorViewModel

    var body: some View {
        VStack(spacing: 6) {
            headerBar
            if viewModel.quotaHeight > 0 {
                QuotaDisclosure(model: viewModel)
            }

            if viewModel.snapshot.items.isEmpty {
                idleSingleRow
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 5) {
                            ForEach(viewModel.snapshot.items) { item in
                                let expanded = viewModel.expandedTaskID == item.id
                                VStack(spacing: 4) {
                                    Button {
                                        viewModel.toggleDetails(for: item.id)
                                    } label: {
                                        TaskRowView(
                                            item: item,
                                            now: viewModel.displayNow,
                                            pulseExpanded: !viewModel.isCollapsedToMenuBar && item.state == .running && viewModel.pulsePhase
                                        )
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityHint(expanded ? "收起详情" : "展开详情")

                                    if expanded { TaskDetailsView(item: item) }
                                }
                                .id(item.id)
                            }
                        }
                    }
                    .onChange(of: viewModel.expandedTaskID) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .frame(width: FloatingStatusPanel.defaultWidth)
        .background(
            ZStack {
                VisualEffectCardBackground()
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.black.opacity(0.32))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
        )
    }

    private var headerBar: some View {
        HStack(spacing: 6) {
            Image(nsImage: OrbitMark.image(ink: .white, dot: .systemBlue))
                .resizable()
                .frame(width: 15, height: 15)
                .accessibilityHidden(true)

            Text("星轨 Orbit")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white)

            if let summaryBadge = overallSummaryText {
                Text(summaryBadge)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
            }

            Spacer(minLength: 4)

            Capsule(style: .continuous)
                .fill(Color.white.opacity(0.22))
                .frame(width: 26, height: 3.5)
                .help("按住任意位置拖动浮窗")

            Spacer(minLength: 4)

            Button {
                viewModel.isPinnedOnTop.toggle()
            } label: {
                Image(systemName: viewModel.isPinnedOnTop ? "pin.fill" : "pin.slash")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(viewModel.isPinnedOnTop ? Color.white.opacity(0.9) : Color.white.opacity(0.45))
                    .frame(width: 20, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(viewModel.isPinnedOnTop ? "已置顶（点击取消置顶）" : "未置顶（点击置顶浮窗）")

            Button {
                viewModel.isCollapsedToMenuBar = true
            } label: {
                Image(systemName: "menubar.arrow.up.rectangle")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .frame(width: 22, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("缩至顶部菜单栏，显示周剩余")
        }
        .frame(height: 20)
    }

    private var idleSingleRow: some View {
        HStack(spacing: 7) {
            StatusDotView(state: .idle, pulseExpanded: false)

            Text(viewModel.snapshot.uncertain ? "暂未检测到任务" : "全部空闲")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))

            Spacer(minLength: 4)

            Text(idleRightText)
                .font(.system(size: 10.5, weight: .regular).monospacedDigit())
                .foregroundStyle(.white.opacity(0.5))
        }
        .padding(.horizontal, 6)
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.white.opacity(0.05))
        )
    }

    private var idleRightText: String {
        guard let last = viewModel.snapshot.lastActiveAt else {
            return "暂无任务"
        }
        let ago = max(0, Int(viewModel.displayNow.timeIntervalSince(last)))
        return "最近 \(AITaskItem.formatRelativeAgo(ago))"
    }

    private var overallSummaryText: String? {
        switch viewModel.snapshot.indicator {
        case .running(let count):
            return "\(count) 运行中"
        case .justFinished(let count):
            return "\(count) 刚完成"
        case .idle:
            return nil
        }
    }
}

/// Same open circle and satellite as the application icon, at menu-bar scale.
enum OrbitMark {
    static func image(ink: NSColor, dot: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let ring = NSBezierPath()
            ring.appendArc(withCenter: NSPoint(x: 9, y: 9), radius: 6.55,
                           startAngle: 79, endAngle: 357, clockwise: false)
            ring.lineCapStyle = .round
            ring.lineWidth = 2.65
            ink.setStroke()
            ring.stroke()
            dot.setFill()
            NSBezierPath(ovalIn: NSRect(x: 12.25, y: 11.15, width: 3.8, height: 3.8)).fill()
            return true
        }
    }
}

/// Prefer the exact installed app marks. The Codex bundle can also host ChatGPT.
@MainActor
private enum BrandImages {
    private static var cache = [WeeklyQuota.Brand: NSImage]()

    static func icon(_ brand: WeeklyQuota.Brand) -> NSImage? {
        if let cached = cache[brand] { return cached }
        let ws = NSWorkspace.shared
        let image: NSImage?
        switch brand {
        case .codex:
            guard let url = ws.urlForApplication(withBundleIdentifier: "com.openai.codex") else { return nil }
            image = NSImage(contentsOf: url.appendingPathComponent("Contents/Resources/icon-codex-light.png"))
                ?? ws.icon(forFile: url.path)
        case .antigravity:
            guard let url = ws.urlForApplication(withBundleIdentifier: "com.google.antigravity") else { return nil }
            image = ws.icon(forFile: url.path)
        case .grok:
            // An independent CLI must not look like another copy of a desktop app.
            image = nil
        case .tool(let label):
            let appNames = ["Cursor Agent":["Cursor"], "Kimi CLI":["Kimi"],
                            "WorkBuddy":["WorkBuddy","WorkBuddy AI"]][label] ?? [label]
            let folders = [FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
                           URL(fileURLWithPath: "/Applications")]
            let candidates = appNames.flatMap { name in folders.map { $0.appendingPathComponent(name + ".app") } }
            guard let url = candidates.first(where: { Bundle(url: $0)?.executableURL != nil }) else { return nil }
            image = ws.icon(forFile: url.path)
        }
        cache[brand] = image
        return image
    }
}

/// Mounted only on a confirmed running brand.
private struct MenuActivityDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let green = Color(red: 0.20, green: 1.0, blue: 0.49)

    var body: some View {
        Group {
            if reduceMotion {
                dot(bright: true)
            } else {
                PhaseAnimator([true, false]) { bright in
                    dot(bright: bright)
                } animation: { _ in .easeInOut(duration: 1.15) }
            }
        }
        .frame(width: 8, height: 8)
        .offset(x: 1.5, y: -1.5)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func dot(bright: Bool) -> some View {
        Circle()
            .fill(Color(white: 0.10))
            .overlay {
                Circle().fill(green).padding(1)
                    .opacity(bright ? 1 : 0.60)
                    .scaleEffect(bright ? 1 : 0.81)
            }
            .shadow(color: green.opacity(bright ? 0.55 : 0), radius: 1.6)
    }
}

struct WeeklyStrip: View {
    let rows: [WeeklyQuota]
    var inMenu = false

    var body: some View {
        HStack(spacing: inMenu ? 4 : 0) {
            ForEach(rows, id: \.brand) { row in
                if !inMenu && row.brand == .tool("Grok Bot") && rows.contains(where: { $0.brand == .tool("Grok Build") }) {
                    Color.clear.frame(width: 4)
                } else if !inMenu && row.brand != rows.first?.brand {
                    Spacer(minLength: 3)
                    Rectangle().fill(.white.opacity(0.16)).frame(width: 1, height: 12)
                    Spacer(minLength: 3)
                }
                HStack(spacing: 2) {
                    Group {
                        if let icon = BrandImages.icon(row.brand) {
                            Image(nsImage: icon).resizable().interpolation(.high)
                        } else {
                            Text(["Grok Build":"GB","Grok Bot":"BT"][row.brand.name] ?? String(row.brand.name.prefix(2)).uppercased())
                                .font(.system(size: 9, weight: .semibold))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 5))
                        }
                    }
                    .frame(width: inMenu ? 18 : 20, height: inMenu ? 18 : 20)
                    .overlay(alignment: .topTrailing) {
                        if row.running { MenuActivityDot() }
                        else if row.notice != nil {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(.system(size: 9, weight: .bold))
                                .symbolRenderingMode(.palette).foregroundStyle(Color.black, Color.orange)
                                .offset(x: 2, y: -1)
                        }
                    }
                    ForEach(row.values, id: \.name) { value in
                        if value.name != row.values.first?.name {
                            Text("/").foregroundStyle(.white.opacity(0.45)).fontWeight(.regular)
                        }
                        Text(value.label)
                            .foregroundStyle(color(value.percent))
                    }
                }
                .help(row.hint)
            }
        }
        .font(.system(size: inMenu ? 11 : 11.5, weight: .semibold).monospacedDigit())
        .foregroundStyle(.white)
        .lineLimit(1)
        .minimumScaleFactor(0.82)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rows.map(\.hint).joined(separator: "，"))
    }

    private func color(_ percent: Int?) -> Color {
        guard let percent else { return .white.opacity(0.62) }
        if percent > 40 && inMenu { return .white }
        return remainingColor(percent)
    }
}

private struct QuotaDisclosure: View {
    @ObservedObject var model: MonitorViewModel

    var body: some View {
        let expanded = model.quotasExpanded
        VStack(spacing: 0) {
            Button {
                model.toggleQuotas()
            } label: {
                HStack(spacing: 5) {
                    if expanded || model.weeklySummary.isEmpty {
                        Text(expanded ? "额度详情" : "已识别工具")
                            .font(.system(size: 11.5, weight: .semibold))
                    } else {
                        let rows = model.weeklySummary
                        if rows.count > 4 || rows.flatMap(\.values).count > 4 {
                            ScrollView(.horizontal, showsIndicators: false) {
                                WeeklyStrip(rows: rows).fixedSize().padding(.vertical, 3)
                            }
                        } else {
                            WeeklyStrip(rows: rows)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.72))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .frame(maxWidth: .infinity)
                .frame(height: expanded ? 28 : 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "已展开" : "已收起")
            .help(expanded ? "收起额度详情" : "点击查看全部额度和重置时间")
            if expanded {
                let details = QuotaBoard(snapshot: model.snapshot, antigravity: model.antigravityQuota,
                                         unavailable: model.quotaUnavailable, grok: model.grokQuota,
                                         grokUnavailable: model.grokUnavailable, now: model.displayNow)
                Group {
                    if model.quotaHeight >= 320 {
                        ScrollView(.vertical) { details }.scrollBounceBehavior(.basedOnSize)
                    } else {
                        details
                    }
                }
                .frame(height: max(0, model.quotaHeight - 28))
                .overlay(alignment: .top) {
                    Color.white.opacity(0.14).frame(height: 1).padding(.horizontal, 9)
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.black.opacity(0.21)))
    }
}

struct QuotaBoard: View {
    let snapshot: MonitorSnapshot
    let antigravity: AntigravityQuota?
    let unavailable: Bool
    let grok: GrokQuota?
    let grokUnavailable: Bool
    let now: Date

    private static let time: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = .autoupdatingCurrent
        format.dateFormat = "MM/dd HH:mm"
        return format
    }()

    var body: some View {
        VStack(spacing: 4) {
            if let codex = snapshot.quota, codex.weekly != nil {
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Text("Codex").font(.system(size: 11.5, weight: .semibold))
                        if let plan = codex.plan {
                            Text(plan.uppercased())
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.white.opacity(0.72))
                        }
                    }
                    .frame(width: 67, alignment: .leading)
                    period("周剩余", codex.weekly, at: codex.sampledAt)
                }
                .frame(height: 18)
                .help(timestamp("Codex", codex.sampledAt))
            }

            if snapshot.antigravityAvailable, let antigravity {
                ForEach(antigravity.groups, id: \.model) { group in
                    if snapshot.quota?.weekly != nil || group.model != antigravity.groups.first?.model { divider }
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("反重力").font(.system(size: 11, weight: .semibold))
                            Text((group.model == "Claude/GPT" ? "第三方模型" : group.model) + (unavailable ? " · 旧" : ""))
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.75))
                        }
                        .frame(width: 67, alignment: .leading)
                        VStack(spacing: 0) {
                            period("周剩余", group.weekly, at: antigravity.sampledAt)
                            period("5 小时剩余", group.hourly, at: antigravity.sampledAt)
                        }
                    }
                    .help(timestamp("反重力 · " + group.model, antigravity.sampledAt) + (unavailable ? " · 刷新失败，显示上次记录" : ""))
                }
            } else if snapshot.antigravityAvailable {
                if snapshot.quota?.weekly != nil { divider }
                HStack {
                    Text("反重力").font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Text(unavailable ? "暂时无法读取额度" : "正在读取额度…")
                        .font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.75))
                }
                .frame(height: 18)
            }
            if snapshot.hasGrok {
                if snapshot.quota?.weekly != nil || snapshot.antigravityAvailable { divider }
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Text(snapshot.grokApps.count > 1 ? "Grok 共享" : "Grok").font(.system(size: 11.5, weight: .semibold))
                        if grokUnavailable && grok != nil {
                            Text("旧").font(.system(size: 9)).foregroundStyle(.white.opacity(0.72))
                        }
                    }
                    .frame(width: 67, alignment: .leading)
                    if let grok {
                        period("周剩余", grok.weekly, at: grok.sampledAt, precise: grok.remaining)
                    } else {
                        Spacer()
                        if grokUnavailable {
                            Link("查看官方用量 ↗", destination: URL(string:"https://grok.com/dashboard/usage")!)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.85))
                        } else {
                            Text("正在读取额度…").font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.75))
                        }
                    }
                }
                .frame(height: 18)
                .help(grokHint)
                if !snapshot.grokApps.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(snapshot.grokApps, id: \.self) { name in
                            let running = snapshot.runningBrands.contains(.tool(name))
                            let build = name == "Grok Build"
                            HStack(spacing: 4) {
                                if let icon = BrandImages.icon(.tool(name)) {
                                    Image(nsImage: icon).resizable().frame(width: 15, height: 15)
                                }
                                Text(name).fontWeight(.medium)
                                Text(running ? "运行中" : build && snapshot.grokRemote == nil ? "云端待查" :
                                    !build && snapshot.grokBotState.notice != nil ? "待确认" :
                                    !build && snapshot.grokBotState == .closed ? "未打开" : "空闲")
                                    .foregroundStyle(running ? Color.green : .white.opacity(0.65))
                            }
                            .font(.system(size: 10.5))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .help(build ? "本机活动回合和官方云任务列表。云端待查表示尚未取得最新结果。" :
                                  snapshot.grokBotState.notice ?? "Grok Bot 侧栏、本地执行与明确标注的云任务")
                        }
                    }.frame(height: 18)
                }
                if snapshot.grokBotState != .closed {
                    HStack {
                        Text(snapshot.grokBotState.notice ?? "Grok Bot 侧栏已连接")
                            .foregroundStyle(snapshot.grokBotState.notice == nil ? Color.white.opacity(0.75) : Color.orange)
                            .lineLimit(1).minimumScaleFactor(0.82)
                        Spacer(minLength: 3)
                        Button("监测设置…") { MonitorBridge.openSettings(for: "Grok Bot", state: snapshot.grokBotState) }
                            .buttonStyle(.plain).foregroundStyle(.cyan)
                            .help("在星轨监测中为 Grok Bot 单独授权或停用。若提示整机权限，请取消。")
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .frame(height: 18)
                }
            }
            ForEach(snapshot.cloud, id: \.name) { monitor in
                if monitor.name != snapshot.cloud.first?.name || hasPrimary { divider }
                cloudRow(monitor)
            }
            ForEach(snapshot.providers.filter { snapshot.usage[$0] != nil }, id: \.self) { name in
                if hasPrimary || !snapshot.cloud.isEmpty || name != snapshot.usage.keys.sorted().first { divider }
                let windows = snapshot.usage[name] ?? []
                VStack(spacing: 0) {
                    ForEach(windows.indices, id: \.self) { i in
                        let entry = windows[i]
                        HStack(spacing: 6) {
                            Text(i == 0 ? name : "")
                                .font(.system(size: 10.5, weight: .semibold))
                                .frame(width: 67, alignment: .leading)
                            period(entry.balance == nil ? entry.label : "余额", entry.window, at: entry.sampledAt, balance: entry.balance)
                        }
                        .frame(height: 18)
                        .help(timestamp(name + " · " + entry.label, entry.sampledAt))
                    }
                }
            }
            if !snapshot.unmetered.isEmpty {
                if hasPrimary || !snapshot.cloud.isEmpty || !snapshot.usage.isEmpty { divider }
                HStack(spacing: 6) {
                    Text("已识别")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                        .frame(width: 67, alignment: .leading)
                    ViewThatFits(in: .horizontal) {
                        Text(snapshot.unmetered.joined(separator: "   ·   ")).fixedSize()
                        Text(snapshot.unmetered.prefix(2).joined(separator: " · ") + "  等 \(snapshot.unmetered.count) 个")
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 18)
                .help("已识别的本机工具，不计入运行数。仅在获取到可靠用量时展示额度。\n" + snapshot.unmetered.joined(separator: "、"))
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 9)
        .lineLimit(1)
        .minimumScaleFactor(0.88)
        .monospacedDigit()
        .foregroundStyle(.white)
    }

    private var hasPrimary: Bool {
        snapshot.quota?.weekly != nil || snapshot.antigravityAvailable || snapshot.hasGrok
    }

    private func cloudRow(_ monitor: CloudMonitor) -> some View {
        HStack(spacing: 5) {
            Text(monitor.name == CopilotCloud.name ? "Copilot" : monitor.name).fontWeight(.semibold).frame(width: 67, alignment: .leading)
            Text(monitor.summary).foregroundStyle(.white.opacity(0.76))
            Spacer(minLength: 1)
            if monitor.name == CopilotCloud.name {
                if monitor.enabled {
                    Button("停用") {
                        UserDefaults.standard.removeObject(forKey: monitor.key)
                        UserDefaults.standard.removeObject(forKey: CopilotCloud.identityKey)
                    }
                } else if let url = CopilotCloud.executable() {
                    Button("接入 gh…") {
                        guard let identity = CopilotCloud.identity(url) else { return }
                        let alert = NSAlert()
                        alert.messageText = "开启 Copilot 云端监测？"
                        alert.informativeText = "使用本机 GitHub CLI 现有登录，只读查询当前账号正在执行的代理任务。不会发送本机项目或新建任务。工具更新后需要重新开启。\n" + url.path
                        alert.addButton(withTitle:"开启监测")
                        alert.addButton(withTitle:"取消")
                        guard alert.runModal() == .alertFirstButtonReturn else { return }
                        UserDefaults.standard.set(identity, forKey: CopilotCloud.identityKey)
                        UserDefaults.standard.set(true, forKey: monitor.key)
                    }.foregroundStyle(.cyan)
                } else {
                    Text("需 Homebrew gh").foregroundStyle(.secondary)
                }
            } else if #available(macOS 27.3, *) {
                Button("监测设置…") { MonitorBridge.openSettings(for: monitor.name, state: monitor.state) }
                    .foregroundStyle(.cyan)
                    .help("在星轨监测中按应用单独授权或停用。若提示整机权限，请取消。")
            } else {
                Text("需 macOS 27.3").foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 10.5, weight: .medium))
        .frame(height: 18)
        .help(monitor.name == CopilotCloud.name ? "通过本机已登录的 gh 查询当前账号。若工具更新后无法读取，请停用后重新开启。" : "显示应用的任务列表以监测本机和云端任务，打开用量面板以更新可读取的额度。隐藏或不兼容的控件无法读取。")
    }

    private var grokHint: String {
        let title = snapshot.grokApps.count > 1 ? "Grok · 同账号 Bot 和 Build 共享周额度" : "Grok 周额度"
        guard let grok, let reset = grok.weekly.resetsAt, reset > now else {
            return title + (grokUnavailable ? " · 暂时无法刷新" : " · 等待更新")
        }
        let precise = String(format: "%.2f%%", grok.remaining)
        let time = reset.formatted(date: .abbreviated, time: .standard)
        return timestamp(title, grok.sampledAt) + "\n剩余 " + precise + " · 重置 " + time +
            (grokUnavailable ? " · 刷新失败，显示上次记录" : "")
    }

    private func timestamp(_ name: String, _ date: Date?) -> String {
        guard let date else { return name + " · 暂无额度记录" }
        return name + " · 最近记录 " + Self.time.string(from: date) + " · 重置时间为本地时间"
    }

    private var divider: some View {
        Rectangle().fill(.white.opacity(0.13)).frame(height: 1)
    }

    private func period(_ name: String, _ window: QuotaWindow?, at sampledAt: Date?, precise: Double? = nil, balance: String? = nil) -> some View {
        let expired = window?.minutes == 0 ? (window?.resetsAt.map { $0 <= now } ?? false) : window?.isExpired(at: now, sampledAt: sampledAt ?? now) == true
        let percent = expired ? nil : window?.remainingPercent
        let reset = expired ? nil : window?.resetsAt
        let label = percent.map { value in
            precise.map { String(format: "%.1f%%", $0) } ?? "\(value)%"
        } ?? (expired ? "待更新" : balance ?? "—")
        return HStack(spacing: 2) {
            Text(name).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.white.opacity(0.82))
            Spacer(minLength: 0)
            Text(label)
                .font(.system(size: percent == nil ? 10 : 12, weight: .semibold))
                .foregroundStyle(percent.map(remainingColor) ?? .white.opacity(0.7))
            if let reset {
                Text("重置 " + Self.time.string(from: reset))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 108, alignment: .trailing)
            }
        }
        .frame(height: 17)
        .accessibilityElement(children: .combine)
    }
}

private struct TaskRowView: View {
    let item: AITaskItem
    let now: Date
    let pulseExpanded: Bool

    var body: some View {
        HStack(spacing: 7) {
            StatusDotView(state: item.state, pulseExpanded: pulseExpanded)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(item.projectName)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(item.state == .running ? 0.96 : 0.78))
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let tag = item.metadataTag {
                    Text(tag)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.58))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 4)

            if item.executor != .other || item.tokenUsage != nil {
                TokenCapsule(percent: item.tokenUsage?.remainingPercent)
            }
            ExecutorBadgeView(executor: item.executor, name: item.executorName, highlightMCP: item.viaMCP)
                .fixedSize()

            Text(item.formattedTime(now: now))
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(item.state == .running ? Color.white.opacity(0.90) : Color.white.opacity(0.58))
                .frame(minWidth: 38, alignment: .trailing)
        }
        .padding(.horizontal, 7)
        .frame(height: item.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.white.opacity(item.state == .running ? 0.085 : 0.045))
        )
        .help(item.tooltipText)
    }
}

private func remainingColor(_ percent: Int) -> Color {
    if percent < 15 { return .red }
    if percent <= 40 { return .orange }
    return Color(red: 0.26, green: 0.91, blue: 0.76)
}

private struct TokenCapsule: View {
    let percent: Int?

    var body: some View {
        let color = percent.map(remainingColor) ?? .white.opacity(0.5)
        HStack(spacing: 4) {
            ZStack {
                Circle().stroke(color.opacity(0.25), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: CGFloat(percent ?? 0) / 100)
                    .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 13, height: 13)
            Text(percent.map { "CTX \($0)%" } ?? "CTX —")
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
        }
        .foregroundStyle(color)
        .padding(.horizontal, 6)
        .frame(height: 19)
        .background(Capsule().fill(color.opacity(0.12)))
        .fixedSize()
        .accessibilityLabel(percent.map { "上下文剩余 \($0)%" } ?? "暂无用量")
    }
}

private struct TaskDetailsView: View {
    let item: AITaskItem

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            field("模型", item.modelName ?? "未知")
            if let usage = item.tokenUsage {
                usageDetails(usage)
            } else {
                Text("暂无 Token 用量记录").foregroundStyle(.white.opacity(0.6))
            }
            field("目录", item.workingDirectory.isEmpty ? "未知" : item.workingDirectory)
            field("权限", item.accessMode?.detailedLabel ?? "未提供")
        }
        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
        .foregroundStyle(.white.opacity(0.92))
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: item.detailHeight, maxHeight: item.detailHeight, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.2)))
    }

    @ViewBuilder
    private func usageDetails(_ usage: TokenUsageInfo) -> some View {
        let percent = usage.remainingPercent
        let color = remainingColor(percent)
        HStack {
            Text("上下文剩余 \(percent)%").foregroundStyle(color)
            Spacer()
            Text("已用 \(usage.contextUsedTokens.formatted()) / \(usage.contextWindowTokens.formatted())")
        }
        GeometryReader { bounds in
            let fraction = CGFloat(usage.contextUsedTokens) / CGFloat(max(1, usage.contextWindowTokens))
            Capsule().fill(Color.white.opacity(0.14))
                .overlay(alignment: .leading) {
                    Capsule().fill(color).frame(width: bounds.size.width * min(1, max(0, fraction)))
                }
        }
        .frame(height: 4)
        .padding(.vertical, 2)
        .accessibilityElement()
        .accessibilityLabel("上下文已用")
        .accessibilityValue("\(100 - percent)%")
        HStack(spacing: 4) {
            metric("本轮输入", usage.lastInputTokens)
            metric("缓存命中", usage.lastCachedTokens)
            metric("本轮输出", usage.lastOutputTokens)
        }
        if let total = usage.sessionTotalTokens {
            field("会话累计", total.formatted() + " Token")
        }
    }

    private func metric(_ label: String, _ count: Int?) -> some View {
        VStack(spacing: 2) {
            Text(label).foregroundStyle(.white.opacity(0.6))
            Text(count?.formatted() ?? "—").minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.06)))
    }

    private func field(_ label: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Text(label).foregroundStyle(.white.opacity(0.6))
            Spacer(minLength: 0)
            Text(value)
                .truncationMode(.middle)
                .minimumScaleFactor(0.87)
                .help(value)
        }
        .frame(height: 15)
    }
}

private struct ExecutorBadgeView: View {
    let executor: ExecutorKind
    let name: String
    let highlightMCP: Bool

    var body: some View {
        Text(name)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(badgeForeground)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule(style: .continuous)
                    .fill(badgeBackground)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(highlightMCP ? Color(red: 0.70, green: 0.52, blue: 1.0).opacity(0.75) : badgeBorder, lineWidth: 0.8)
            )
    }

    private var badgeForeground: Color {
        switch executor {
        case .antigravity:
            return Color(red: 0.86, green: 0.78, blue: 1.0)
        case .codex:
            return Color(red: 0.62, green: 0.96, blue: 0.84)
        case .other:
            return Color(red: 1.0, green: 0.86, blue: 0.58)
        }
    }

    private var badgeBackground: Color {
        switch executor {
        case .antigravity:
            return Color(red: 0.50, green: 0.28, blue: 0.92).opacity(0.34)
        case .codex:
            return Color(red: 0.06, green: 0.64, blue: 0.50).opacity(0.34)
        case .other:
            return Color(red: 0.88, green: 0.52, blue: 0.08).opacity(0.34)
        }
    }

    private var badgeBorder: Color {
        switch executor {
        case .antigravity:
            return Color(red: 0.68, green: 0.52, blue: 1.0).opacity(0.45)
        case .codex:
            return Color(red: 0.22, green: 0.85, blue: 0.68).opacity(0.45)
        case .other:
            return Color(red: 0.96, green: 0.68, blue: 0.24).opacity(0.45)
        }
    }
}

private struct StatusDotView: View {
    let state: TaskRunState
    let pulseExpanded: Bool

    var body: some View {
        ZStack {
            if state == .running {
                Circle()
                    .fill(dotColor.opacity(0.35))
                    .frame(width: 12, height: 12)
                    .scaleEffect(pulseExpanded ? 1.25 : 0.75)
                    .opacity(pulseExpanded ? 0.15 : 0.65)
            }
            Circle()
                .fill(dotColor)
                    .frame(width: 7.5, height: 7.5)
                    .opacity(state == .running && pulseExpanded ? 0.58 : 1.0)
        }
        .frame(width: 12, height: 12)
        .animation(.easeInOut(duration: 1.6), value: pulseExpanded)
    }

    private var dotColor: Color {
        switch state {
        case .running:
            return Color(red: 0.18, green: 0.90, blue: 0.46)
        case .justFinished:
            return Color(red: 0.24, green: 0.76, blue: 0.98)
        case .idle:
            return Color.white.opacity(0.35)
        }
    }
}
