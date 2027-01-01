import Foundation

enum ScopedAccessTests {
    static func run() throws {
        var checks = 0
        var failures = [String]()
        func check(_ ok: Bool, _ title: String) {
            checks += 1
            if !ok { failures.append(title) }
        }

        let bot = "com.anysphere.sand"
        let cursor = "com.todesktop.230313mzl4w4u92"
        let cases = [
            ("Grok Bot", "Grok Bot.app", bot),
            ("WorkBuddy", "WorkBuddy.app", "com.tencent.workbuddy.mac"),
            ("WorkBuddy", "WorkBuddy.app", "com.workbuddy.workbuddy"),
            ("WorkBuddy", "WorkBuddy AI.app", "com.workbuddy.workbuddy-ai"),
            ("Claude", "Claude.app", "com.anthropic.claudefordesktop"),
            ("Gemini", "Gemini.app", "com.google.GeminiMacOS"),
            ("Cursor", "Cursor.app", cursor)
        ]
        for (name, file, id) in cases {
            check(!ScopedAccess.teams(name: name, file: file, id: id).isEmpty, "known app " + id)
            check(ScopedAccess.teams(name: name, file: file, id: id + ".helper").isEmpty, "reject helper " + id)
            check(ScopedAccess.teams(name: "Other", file: file, id: id).isEmpty, "unknown name " + id)
        }
        check(ScopedAccess.teams(name: "Cursor", file: "Grok Build.app", id: cursor).isEmpty, "Grok Build is not Cursor")
        check(ScopedAccess.teams(name: "Grok Bot", file: "Grok Build.app", id: bot).isEmpty, "reject wrongly named Bot")
        check(ScopedAccess.teams(name: "Grok Bot", file: "Grok Bot.app", id: cursor).isEmpty, "reject Build ID")
        check(ScopedAccess.teams(name: "Grok Build", file: "Grok Build.app", id: cursor).isEmpty, "Build uses no AX")
        let url = URL(fileURLWithPath: "/Applications/Cursor.app")
        let alias = URL(fileURLWithPath: "/Applications/Grok Build.app")
        check(ScopedAccess.unique(url, among: [url, url]), "same path registered twice")
        check(!ScopedAccess.unique(url, among: [alias, url]), "shared ID across two apps")
        check(!ScopedAccess.unique(url, among: [URL(fileURLWithPath: "/Applications/Other/Cursor.app")]), "duplicate install")

        // Exercise only the policy with fake results. No calls to AX or the workspace.
        var queried = [String]()
        func decide(supported: Bool = true, full: Bool = false, id: String? = bot, access: Bool = false) -> ScopedAccess.Decision {
            queried.removeAll()
            return ScopedAccess.decide(supported: supported, global: {
                queried.append("full")
                return full
            }, identity: { id }, allowed: {
                queried.append($0)
                return access
            })
        }
        check(decide(supported: false) == .blocked(.unsupported) && queried.isEmpty, "older OS must never query AX")
        check(decide(full: true, access: true) == .blocked(.excessAccess) && queried == ["full"], "block global trust first")
        check(decide(id: nil) == .blocked(.unavailable) && queried == ["full"], "unknown identity never targeted")
        check(decide() == .missing(bot) && queried == ["full", bot], "only the verified ID can be requested")
        check(decide(access: true) == .allowed(bot) && queried == ["full", bot], "single grant")
        check(decide() == .missing(bot), "never cache authorization across polls")

        var reads = 0
        var next = ScopedAccess.Decision.allowed(bot)
        func poll(_ first: ScopedAccess.Decision, then last: ScopedAccess.Decision) -> CloudSample {
            next = first
            return ScopedAccess.sample(decision: { next }, collect: {
                reads += 1
                next = last
                return CloudSample(state: .working(1))
            })
        }
        check(poll(.blocked(.excessAccess), then: .allowed(bot)).state == .excessAccess && reads == 0, "no reading on full trust")
        check(poll(.missing(bot), then: .allowed(bot)).state == .needsAccess && reads == 0, "no reading without a grant")
        check(poll(.allowed(bot), then: .blocked(.excessAccess)).state == .excessAccess, "discard on scope change")
        check(poll(.allowed(bot), then: .missing(bot)).state == .needsAccess, "discard on revoke")
        check(poll(.allowed(bot), then: .allowed(cursor)).state == .unavailable, "discard on PID reuse")
        check(poll(.allowed(bot), then: .allowed(bot)).state == .working(1), "accept stable scope")

        struct Node {
            let role: String
            var classes: [String] = []
            var subrole = ""
            var label = ""
            var children: [Node] = []
        }
        var forbidden = 0
        let status = Node(role: "AXButton", label: "Bot, Working")
        let list = Node(role: "AXGroup", label: "Bot 列表", children: [status])
        let chat = Node(role: "AXGroup", classes: ["chat-messages"], label: "private", children: [list])
        let log = Node(role: "AXGroup", subrole: "AXApplicationLog", label: "private", children: [list])
        func inspect(_ roots: [Node], expired: Bool = false) -> GrokBotState {
            GrokBotState.inspectBotList(roots: roots, attribute: { node, key in
                switch key {
                case "AXRole": return node.role
                case "AXSubrole": return node.subrole
                case "AXDOMClassList": return node.classes
                case "AXDescription":
                    if node.label == "private" { forbidden += 1 }
                    return node.label
                case "AXValue", "AXTitle": forbidden += 1
                default: break
                }
                return nil
            }, children: { Array($0.children.prefix($1)) }, timedOut: { expired })
        }
        check(inspect([status]) == .unavailable, "no Bot status outside the sidebar")
        check(inspect([chat, log]) == .unavailable && forbidden == 0, "skip chat before reading labels")
        check(inspect([list], expired: true) == .unavailable, "no stale Bot status")
        check(inspect([Node(role: "AXList", label: "Bot list", children: [
            Node(role: "AXStaticText", label: "private"), status,
            Node(role: "AXButton", label: "Bot, 待确认"), chat
        ])]) == .working(1) && forbidden == 0, "only sidebar button labels")
        check(inspect([Node(role: "AXGroup", label: "Bot列表", children: [
            Node(role: "AXButton", label: "Bot, 待确认")
        ])]) == .idle, "no activity for idle Bot")

        let blocked = Node(role: "AXStaticText", classes: ["message-content"], label: "private")
        let panel = Node(role: "AXGroup", label: "Usage limits", children: [
            blocked, Node(role: "AXRow", children: [blocked, blocked])
        ])
        let meter = CloudReader.inspect(name: "WorkBuddy", roots: [panel], now: Date(), attribute: { node, key in
            switch key {
            case "AXRole": return node.role
            case "AXDOMClassList": return node.classes
            case "AXDescription", "AXValue":
                if node.label == "private" { forbidden += 1 }
                return node.label
            default: return nil
            }
        }, children: { Array($0.children.prefix($1)) }, timedOut: { false })
        check(meter.quotas.isEmpty && forbidden == 0, "skip messages even in a quota panel")

        print("Scoped access checks", checks, "failures", failures.count)
        if !failures.isEmpty {
            print(failures)
            throw NSError(domain: "ScopedAccessTests", code: failures.count)
        }
    }
}
