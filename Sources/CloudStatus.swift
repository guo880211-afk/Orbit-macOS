import Foundation
import ApplicationServices

enum CloudReader {
    static func readAuthorized(_ target: ScopedAccess.Target) -> CloudSample {
        let name = target.name
        let deadline = ProcessInfo.processInfo.systemUptime + 0.25
        func timedOut() -> Bool { ProcessInfo.processInfo.systemUptime >= deadline }
        func nodes(_ node: AXUIElement, _ key: String, _ limit: Int) -> [AXUIElement] {
            guard !timedOut() else { return [] }
            var values: CFArray?
            guard AXUIElementCopyAttributeValues(node, key as CFString, 0, limit, &values) == .success else { return [] }
            return values as? [AXUIElement] ?? []
        }
        let app = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(app, 0.06)
        let roots = nodes(app, kAXWindowsAttribute, 3)
        return inspect(name: name, roots: roots, now: Date(), attribute: { node, key in
            guard !timedOut() else { return nil }
            if key == kAXRoleAttribute { AXUIElementSetMessagingTimeout(node, 0.05) }
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(node, key as CFString, &value) == .success else { return nil }
            return value
        }, children: { nodes($0, kAXChildrenAttribute, $1) }, timedOut: timedOut)
    }

    private static let scopes: [String: Set<String>] = [
        "WorkBuddy": ["任务列表", "云端任务", "云端任务列表", "最近任务", "tasks", "task list", "cloud tasks", "recent tasks"],
        "Gemini": ["activity view", "task activity", "后台任务", "活动视图", "任务动态"],
        "Claude": ["sessions", "remote sessions", "cloud sessions", "code sessions", "会话列表", "远程会话", "云端会话"],
        "Cursor": ["agents", "agent list", "cloud agents", "background agents", "智能体列表", "云端智能体", "后台智能体"]
    ]
    private static let active: Set<String> = [
        "进行中", "规划中", "执行中", "运行中", "工作中", "running", "working", "in progress", "planning"
    ]
    private static let inactive: Set<String> = [
        "已完成", "已完成未读", "已归档", "待确认", "待处理", "等待确认", "已暂停", "已取消", "失败", "排队中",
        "waiting", "done", "completed", "completed, unread", "failed", "archived", "needs attention",
        "idle", "pending", "waiting for input", "stopped", "已停止", "queued", "paused", "canceled", "cancelled", "blocked"
    ]

    // Restrict status reads to an accessibility badge inside a task row. In particular, a
    // WorkBuddy section heading can show an aggregate icon even while the group is collapsed.
    static func inspect<Node>(name: String, roots: [Node], now: Date, attribute: (Node, String) -> Any?,
                              children: (Node, Int) -> [Node], timedOut: () -> Bool) -> CloudSample {
        guard let labels = scopes[name] else { return CloudSample(state: .unavailable) }
        let containers: Set<String> = ["AXWindow", "AXSheet", "AXGroup", "AXWebArea", "AXScrollArea",
                                       "AXSplitGroup", "AXTabGroup", "AXLayoutArea", "AXList", "AXTable",
                                       "AXOutline", "AXRow", "AXCell", "AXListItem", "AXButton"]
        let excluded: Set<String> = ["chat", "chat-messages", "messages", "transcript", "chat-transcript",
                                     "editor", "composer", "message-list", "scheduled-tasks", "automations",
                                     "chat-pane", "chat-message", "message-content", "group-header", "section-header"]
        let rows: Set<String> = ["task-row", "task-item", "agent-row", "session-row", "session-item", "agent-item"]
        let badges: Set<String> = ["task-status", "session-status", "agent-status", "status-badge", "status-icon"]
        let quotaLabels: Set<String> = ["用量限制", "使用量限制", "额度用量", "订阅和用量", "套餐与积分", "套餐与用量",
            "usage", "usage limits", "plan & credits", "plans and credits", "plan usage", "subscription and usage"]
        var quotas = [ProviderWindow]()
        var budget = 200
        var count = 0
        var idle = false
        var unknown = false
        var seenIDs = [String: Bool]()
        func text(_ node: Node, _ key: String) -> String {
            guard let s = attribute(node, key) as? String, s.utf8.count <= 196 else { return "" }
            return s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        func classesOf(_ node: Node) -> Set<String>? {
            let classes = attribute(node, kAXDOMClassListAttribute) as? [String] ?? []
            guard classes.count <= 64 else { return nil }
            let values = Set(classes.map { $0.lowercased() })
            return values.isDisjoint(with: excluded) ? values : nil
        }
        func visit(_ node: Node, depth: Int, inList: Bool, inRow: Bool, inQuota: Bool = false) -> Bool? {
            guard budget > 0, depth < 18, !timedOut() else { return nil }
            budget -= 1
            let nodeRole = attribute(node, kAXRoleAttribute) as? String ?? ""
            let isIcon = nodeRole == "AXImage" || nodeRole == "AXProgressIndicator"
            let meter = inQuota && (nodeRole == "AXStaticText" || nodeRole == "AXProgressIndicator")
            guard meter || containers.contains(nodeRole) || (inRow && (isIcon || nodeRole == "AXStaticText")),
                  let classes = classesOf(node) else { return nil }
            if meter {
                let label = text(node, kAXDescriptionAttribute)
                let value = text(node, kAXValueAttribute)
                if let quota = parseQuota(value, now: now) ?? parseQuota(label, now: now) ??
                    parseQuota(label + " " + value, now: now) {
                    quotas.append(quota)
                }
                return nil
            }
            let subrole = nodeRole == "AXGroup" ? text(node, kAXSubroleAttribute) : ""
            guard !["axapplicationlog", "axlandmarkmain", "axlandmarksearch", "axdocumentarticle"].contains(subrole) else { return nil }
            let isRow = ["AXRow", "AXListItem"].contains(nodeRole) || subrole == "axlistitem" ||
                !rows.isDisjoint(with: classes)
            if isRow && !inList && !inQuota { return nil }
            if inRow && (isIcon || subrole == "axapplicationstatus" || !badges.isDisjoint(with: classes)) {
                let desc = text(node, kAXDescriptionAttribute)
                let status = desc.isEmpty ? text(node, kAXValueAttribute) : desc
                let badge = status.isEmpty ? text(node, kAXValueDescriptionAttribute) : status
                if active.contains(badge) { return true }
                if inactive.contains(badge) { return false }
                return nil
            }
            guard containers.contains(nodeRole) else { return nil }
            var list = inList
            var quota = inQuota
            if !inList && !inQuota && ["AXGroup", "AXList", "AXTable", "AXOutline"].contains(nodeRole) {
                let label = text(node, kAXDescriptionAttribute)
                quota = quotaLabels.contains(label) || !classes.isDisjoint(with: ["usage-limits", "quota-panel", "plan-credits"])
                list = labels.contains(label) || !classes.isDisjoint(with: ["task-list","cloud-tasks","cloud-agents","session-list"])
                if ["定时任务", "scheduled tasks", "automations", "对话", "chat", "messages"].contains(label) { return nil }
            }
            let row = list && !inRow && isRow
            if nodeRole == "AXButton" && !row { return nil }
            if row && attribute(node, kAXExpandedAttribute) != nil { return nil }
            let nested = children(node, list && !inRow && !row ? 64 : 10)
            // A labelled meter can expose separate text nodes. Never join text across rows.
            if quota && (2...4).contains(nested.count),
               nested.allSatisfy({ attribute($0, kAXRoleAttribute) as? String == "AXStaticText" && classesOf($0) != nil }) {
                let rowScope = isRow || !classes.isDisjoint(with: ["usage-row", "quota-row", "credit-row"])
                let balance = ["积分余额", "剩余积分", "可用积分", "credit balance", "credits remaining"]
                if rowScope || (inQuota && balance.contains(text(nested[0], kAXValueAttribute))) {
                    let fields = nested.map { text($0, kAXValueAttribute) }
                    if let meter = parseQuota(fields.joined(separator: " "), now: now) { quotas.append(meter) }
                    return nil
                }
            }
            var signal: Bool?
            for child in nested {
                guard !timedOut(), budget > 0 else { break }
                if let flag = visit(child, depth: depth + 1, inList: list, inRow: row || inRow, inQuota: quota) {
                    signal = (signal ?? true) && flag
                }
            }
            if row {
                guard let signal, budget > 0, !timedOut() else { unknown = true; return nil }
                let id = attribute(node, kAXDOMIdentifierAttribute) as? String ?? ""
                if !id.isEmpty {
                    if let earlier = seenIDs[id] {
                        if earlier != signal {
                            if earlier { count -= 1 }
                            unknown = true
                            seenIDs[id] = false
                        }
                        return nil
                    }
                    seenIDs[id] = signal
                }
                if signal { count += 1 } else { idle = true }
            }
            return inRow ? signal : nil
        }
        for root in roots {
            _ = visit(root, depth: 0, inList: false, inRow: false)
            if count > 0 { break }
        }
        let state: GrokBotState = count > 0 ? .working(count) :
            (idle && !unknown && budget > 0 && !timedOut() ? .idle : .unavailable)
        // If separate pools cannot be identified, never choose or combine conflicting figures.
        let unique = Dictionary(grouping: quotas, by: \.label).compactMap { _, values in
            values.allSatisfy { $0 == values.first } ? values.first : nil
        }
        return CloudSample(state: state, quotas: unique.sorted { $0.window.minutes > $1.window.minutes })
    }
}

extension CloudReader {
    // Accept both “used” and “remaining”, but never infer a period or a reset from a subscription expiry.
    private static func parseQuota(_ text: String, now: Date) -> ProviderWindow? {
        guard !text.isEmpty, text.utf8.count <= 196,
              text.contains("%") || text.contains("％") || text.contains("积分") || text.contains("credit") ||
              text.contains("重置") || text.contains("reset") else { return nil }
        var label = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var reset: Date?
        if let marker = label.range(of: #"[\s,，·|•]*\b(?:reset time|resets?(?: at)?)\s*[:：]?\s*|[\s,，·|•]*重置(?:时间|于)?\s*[:：]?\s*"#, options: .regularExpression) {
            let stamp = String(label[marker.upperBound...]).uppercased()
                .replacingOccurrences(of: "年", with: "-").replacingOccurrences(of: "月", with: "-")
                .replacingOccurrences(of: "日", with: "")
            label = String(label[..<marker.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if stamp.contains("T") {
                let iso = ISO8601DateFormatter()
                if stamp.contains(".") { iso.formatOptions.insert(.withFractionalSeconds) }
                reset = iso.date(from: stamp)
            } else if stamp.range(of: #"^\d{4}-\d{1,2}-\d{1,2} \d{1,2}:\d{2}(:\d{2})?$"#, options: .regularExpression) != nil {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = stamp.filter { $0 == ":" }.count == 1 ? "yyyy-MM-dd HH:mm" : "yyyy-MM-dd HH:mm:ss"
                reset = formatter.date(from: stamp)
            }
            if let reset, reset <= now { return nil }
        }
        if let expiry = label.range(of: #"[，,·|•]\s*(订阅到期|有效期至|expires )"#, options: .regularExpression) {
            label = String(label[..<expiry.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func match(_ pattern: String) -> [String]? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let result = regex.firstMatch(in: label, range: NSRange(label.startIndex..., in: label)) else { return nil }
            return (1..<result.numberOfRanges).map { i in
                Range(result.range(at:i), in: label).map { String(label[$0]) } ?? ""
            }
        }
        if let parts = match(#"^(?:积分余额|剩余积分|可用积分|credits remaining|credit balance)\s*[:：]?\s*((?:[0-9]{1,3}(?:,[0-9]{3}){1,3}|[0-9]{1,12})(?:\.[0-9]{1,3})?)\s*(?:积分|credits)?$"#) {
            return ProviderWindow(label: "积分", window: QuotaWindow(minutes: 0, remainingPercent: nil, resetsAt: reset),
                                  sampledAt: now, balance: parts[0].replacingOccurrences(of: ",", with: "") + " 积分")
        }
        let unitPattern = #"^(本周|每周|周|weekly|本月|月|monthly|每日|今日|日|daily|[1-9][0-9]?\s*(?:h|hours?|小时))\s*(?:额度|限额|limits?|quota)?"#
        let unit: String
        var remaining: Int?
        if let parts = match(unitPattern + #"[\s·：:]*([a-z]+|剩余|可用|已用|已使用|已消耗)?(?:额度)?\s*([0-9]{1,3}(?:\.[0-9]{1,3})?)\s*[%％]\s*(used|remaining|left)?$"#),
           let number = Double(parts[2]), (0...100).contains(number), parts[1].isEmpty != parts[3].isEmpty {
            unit = parts[0]
            switch parts[1] + parts[3] {
            case "剩余", "可用", "left", "remaining": remaining = Int(number.rounded())
            case "已用", "已使用", "已消耗", "used": remaining = Int((100 - number).rounded())
            default: return nil
            }
        } else if reset != nil, let parts = match(unitPattern + "$") {
            unit = parts[0]
        } else { return nil }
        let units: (String,Int)
        switch unit {
        case "本周", "每周", "周", "weekly": units = ("周", 10080)
        case "月", "本月", "monthly": units = ("月", 43200)
        case "每日", "今日", "日", "daily": units = ("日", 1440)
        default:
            guard let hours = Int(unit.prefix(while: { $0.isNumber })), hours < 24 else { return nil }
            units = ("\(hours) 小时", hours * 60)
        }
        return ProviderWindow(label: units.0, window: QuotaWindow(minutes: units.1,
            remainingPercent: remaining, resetsAt: reset), sampledAt: now)
    }
}
