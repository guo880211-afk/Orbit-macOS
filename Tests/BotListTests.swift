import Foundation
import ApplicationServices

enum BotListTests {
    struct Node {
        let role: String
        let label: String
        let children: [Node]
        init(_ role: String, _ label: String = "", _ children: [Node] = []) {
            self.role = role
            self.label = label
            self.children = children
        }
    }
    static func run() {
        let working = Node("AXButton", "Grok Bot, 主 Bot, 工作中")
        let pinned = Node("AXGroup", "Pinned Bots", [Node("AXButton", "First, Idle")])
        let list = Node("AXList", "Bot 列表", [working])
        let chat = Node("AXGroup", "chat", [working])
        var count = 0
        func check(_ roots: [Node], _ expected: GrokBotState, expired: Bool = false) {
            let result = GrokBotState.inspectBotList(roots: roots, attribute: { node, key in
                switch key {
                case kAXRoleAttribute: return node.role
                case kAXDescriptionAttribute: return node.label
                default: return nil
                }
            }, children: { node, limit in Array(node.children.prefix(limit)) }, timedOut: { expired })
            count += 1
            precondition(result == expected, "Bot list \(count): \(result)")
        }
        check([pinned, list], .working(1))
        check([Node("AXGroup", "已置顶的 Bot", [working]), list], .working(1))
        check([chat], .unavailable)
        check([pinned, chat], .idle)
        check([Node("AXGroup","Bot List", [Node("AXStaticText","Bot, working")])], .unavailable)
        check([list], .unavailable, expired: true)
        check([Node("AXGroup","Bot List", [working,Node("AXButton","No. 2, Working")])], .working(2))
        check([Node("AXGroup","Bot List", [Node("AXButton","Bot, 待批准")])], .idle)
        check([Node("AXGroup","Bot List", [Node("AXButton","Bot, 待批准")]),Node("AXWindow","",[list])], .working(1))
        print("BotListTests: \(count) passed")
    }
}
