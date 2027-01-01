import Foundation
import ApplicationServices

extension GrokBotState {
    static func readAuthorized(_ target: ScopedAccess.Target) -> GrokBotState {
        let app = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        let deadline = ProcessInfo.processInfo.systemUptime + 0.55
        func timedOut() -> Bool { ProcessInfo.processInfo.systemUptime >= deadline }
        func nodes(_ node: AXUIElement, _ key: String, _ limit: Int) -> [AXUIElement] {
            guard !timedOut() else { return [] }
            var values: CFArray?
            guard AXUIElementCopyAttributeValues(node, key as CFString, 0, limit, &values) == .success else { return [] }
            return values as? [AXUIElement] ?? []
        }
        return inspectBotList(roots: nodes(app, kAXWindowsAttribute, 4), attribute: { node, key in
            guard !timedOut() else { return nil }
            if key == kAXRoleAttribute { AXUIElementSetMessagingTimeout(node, 0.08) }
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(node, key as CFString, &value) == .success else { return nil }
            return value
        }, children: { nodes($0, kAXChildrenAttribute, $1) }, timedOut: timedOut)
    }

    static func inspectBotList<Node>(roots: [Node], attribute: (Node, String) -> Any?,
                                     children: (Node, Int) -> [Node], timedOut: () -> Bool) -> GrokBotState {
        let containers: Set<String> = ["AXWindow","AXGroup","AXScrollArea","AXSplitGroup","AXWebArea","AXList",
                                       "AXLayoutArea","AXTabGroup","AXRow","AXListItem","AXOutline"]
        let excluded: Set<String> = ["chat","chat-messages","messages","transcript","chat-transcript","editor",
                                     "composer","message-list","chat-pane","chat-message","message-content"]
        let lists: Set<String> = ["bot 列表","bot列表","bot list","pinned bots","已置顶的 bot","已置頂的 bot"]
        var budget = 230
        var observed = false
        // A pinned Bot may also occur in the regular list or a second window.
        var working = Set<String>()
        func label(_ node: Node) -> String {
            for key in [kAXDescriptionAttribute, kAXTitleAttribute] {
                if let s = attribute(node, key) as? String, !s.isEmpty { return s }
            }
            return ""
        }
        func visit(_ node: Node, depth: Int, inList: Bool) {
            guard depth < 20, budget > 0, !timedOut() else { return }
            budget -= 1
            guard let role = attribute(node, kAXRoleAttribute) as? String else { return }
            if inList && role == "AXButton" {
                if let classes = attribute(node, kAXDOMClassListAttribute) as? [String],
                   !excluded.isDisjoint(with: classes) { return }
                let text = label(node)
                if !text.isEmpty { observed = true }
                if isWorking(text) { working.insert(text) }
                return
            }
            guard containers.contains(role) else { return }
            if role == "AXGroup" || role == "AXList" {
                if let classes = attribute(node, kAXDOMClassListAttribute) as? [String],
                   !excluded.isDisjoint(with: classes) { return }
                if let subrole = attribute(node, kAXSubroleAttribute) as? String,
                   ["AXApplicationLog","AXDocumentArticle","AXLandmarkMain","AXLandmarkSearch"].contains(subrole) { return }
            }
            let scoped = inList || (role == "AXGroup" || role == "AXList") &&
                lists.contains(label(node).trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            for child in children(node, scoped ? 64 : 12) {
                visit(child, depth: depth + 1, inList: scoped)
            }
        }
        for root in roots { visit(root, depth: 0, inList: false) }
        if !working.isEmpty { return .working(min(128, working.count)) }
        return observed && !timedOut() && budget > 0 ? .idle : .unavailable
    }
}
