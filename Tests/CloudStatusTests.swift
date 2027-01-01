import Foundation

enum CloudStatusTests {
    private struct Node {
        let role: String
        var label: String = ""
        var classes: [String] = []
        var children: [Node] = []
        var id: String = ""
        var text: String = ""
    }

    static func run() throws {
        var checks = 0
        var failures = [String]()
        func check(_ ok: Bool, _ title: String) {
            checks += 1
            if !ok { failures.append(title) }
        }
        let now = Date(timeIntervalSince1970: 1_798_761_600)
        var forbiddenReads = 0
        func sample(_ app: String, _ roots: [Node], timeout: Bool = false) -> CloudSample {
            CloudReader.inspect(name: app, roots: roots, now: now, attribute: { item, key in
                switch key {
                case "AXRole": return item.role
                case "AXDOMClassList": return item.classes
                case "AXDOMIdentifier": return item.id
                case "AXDescription", "AXValue":
                    let value = key == "AXValue" ? item.text : item.label
                    if value == "private" { forbiddenReads += 1 }
                    return value
                case "AXTitle": forbiddenReads += 1
                default: break
                }
                return nil
            }, children: { node, limit in Array(node.children.prefix(limit)) }, timedOut: { timeout })
        }
        func row(_ status: String, id: String = "") -> Node {
            Node(role: "AXRow", label: "private", children: [
                Node(role: "AXStaticText", text: "private"), Node(role: "AXImage", label: status)
            ], id: id)
        }
        func list(_ rows: [Node], label: String = "任务列表") -> Node {
            Node(role: "AXList", label: label, children: rows)
        }
        let side = list([row("进行中"), row("规划中"), row("已完成未读"), row("待处理"), row("失败")])
        check(sample("WorkBuddy", [side]).state == .working(2), "WorkBuddy planning and active")
        check(sample("WorkBuddy", [list([row("待确认"), row("已归档"), row("已完成")])]).state == .idle, "waiting or done")
        check(sample("WorkBuddy", [list([row("进行中", id: "same"),row("进行中", id: "same")])]).state == .working(1), "same task twice")
        check(sample("WorkBuddy", [list([Node(role:"AXImage", label:"进行中"),
            Node(role:"AXButton",label:"进行中"), Node(role:"AXStaticText",text:"private")])]).state == .unavailable, "aggregate, filter or title")
        check(sample("WorkBuddy", [list([row("正在同步"), row("不是进行中")])]).state == .unavailable, "unknown status")
        check(sample("WorkBuddy", [list([row("进行中")], label:"定时任务")]).state == .unavailable, "scheduled job switch")
        check(sample("WorkBuddy", [side], timeout:true).state == .unavailable, "timed out")
        check(sample("Claude", [list([row("Working"), row("Needs attention")], label:"Sessions")]).state == .working(1), "Claude sessions")
        for name in ["Cursor"] {
            check(sample(name, [list([row("Running"), row("Waiting")], label:"Cloud Agents")]).state == .working(1), "cloud agents " + name)
        }
        check(sample("Other", [side]).state == .unavailable, "no unknown apps")
        check(sample("WorkBuddy", [Node(role:"AXGroup", classes:["chat-messages"], children:[side])]).state == .unavailable, "excluded chat subtree")
        check(sample("WorkBuddy", [list([Node(role:"AXRow", label:"private", children:[Node(role:"AXStaticText",text:"private")])])]).state == .unavailable, "no state in text")
        func panel(_ rows: [String], _ title: String = "用量限制") -> [ProviderWindow] {
            sample("WorkBuddy", [Node(role:"AXGroup", label:title,
                children:rows.map { Node(role:"AXStaticText", text:$0) })]).quotas
        }
        let weekly = panel(["本周剩余 63.7%，重置于 2027-02-01 16:00"])
        check(weekly.first?.window.minutes == 10080 && weekly.first?.window.remainingPercent == 64 &&
              weekly.first?.window.resetsAt != nil, "weekly percent and reset")
        let used = panel(["5h limit · 12% used · resets 2027-02-01T02:00:00Z"], "Usage limits")
        check(used.first?.window.minutes == 300 && used.first?.window.remainingPercent == 88 &&
              used.first?.window.resetsAt == ISO8601DateFormatter().date(from:"2027-02-01T02:00:00Z"), "five-hour used")
        check(panel(["本月已用 100%"]).first?.window.remainingPercent == 0, "exhausted")
        check(panel(["本周剩余 0%"]).first?.window.remainingPercent == 0, "explicit zero")
        check(panel(["积分余额：1,280.5"], "套餐与积分").first?.balance == "1280.5 积分", "WorkBuddy credits")
        check(panel(["剩余积分 188，重置时间 2027-02-01 08:00"], "订阅和用量").first?.window.resetsAt != nil, "points reset")
        check(panel(["积分余额 380，订阅到期 2027-02-01 08:00"], "套餐与积分").first?.window.resetsAt == nil, "expiry is not reset")
        check(panel(["周剩余 101%", "周剩余 -3%", "周额度 52%", "资源点余额 500", "订阅到期 2027-01-21",
                     "本周剩余 23%，重置于 2020-01-01 10:00"]).isEmpty, "invalid or stale quota")
        check(panel(["周剩余 68%"], "对话").isEmpty, "do not search conversations for numbers")
        check(panel(["周剩余 50%", "周剩余 40%"]).isEmpty, "no ambiguous model pools")
        check(sample("Gemini", [list([row("Running")], label: "Activity View")]).state == .working(1), "Gemini activity")
        check(sample("WorkBuddy", [list([Node(role:"AXRow", classes:["group-header"],
              children:[Node(role:"AXImage",label:"进行中")])])]).state == .unavailable, "collapsed group")
        check(sample("WorkBuddy", [list([row("进行中", id:"a"), row("待确认", id:"a")])]).state != .working(1),
              "conflicting visible copies of one task")
        check(sample("Claude", [list([row("Done"),row("Not understood")],label:"Sessions")]).state == .unavailable,
              "unknown badge must not imply idle")
        let usageRow = Node(role:"AXRow",children:["5 小时", "已用 84%", "重置时间 2027-01-20 12:01"].map {
            Node(role:"AXStaticText",text:$0)
        })
        let grouped = sample("Gemini",[Node(role:"AXGroup",label:"Usage limits",children:[usageRow])]).quotas
        check(grouped.first?.window.remainingPercent == 16 && grouped.first?.window.resetsAt != nil,
              "read separate fields in one row")
        check(panel(["周剩余额度 8%", "本月已用 7%"]).count == 2, "multiple periods")
        check(panel(["积分余额 18.9，订阅到期 2027-01-20 00:00"], "套餐与积分").first?.balance == "18.9 积分",
              "expiry does not erase points")
        check(panel(["本周已用 10%，重置于 2020-01-01T00:00:00.123Z"]).isEmpty, "expired fractional timestamp")
        let points = Node(role:"AXGroup",children:[Node(role:"AXStaticText",text:"积分余额"),
            Node(role:"AXStaticText",text:"264 积分")])
        let underPlan = Node(role:"AXGroup",label:"套餐与积分",children:[points])
        check(sample("WorkBuddy",[underPlan]).quotas.first?.balance == "264 积分", "WorkBuddy points in two fields")
        check(panel(["周额度：剩余 43%，重置时间 2027年2月1日 08:30"]).first?.window.resetsAt != nil, "Chinese date")
        check(panel(["5h remaining 38%, reset time 2027-02-02 18:35"]).first?.window.resetsAt != nil, "English date")
        check(panel(["weekly 61% used • resets at 2027-01-31 11:00"]).first?.window.remainingPercent == 39, "weekly used")
        let unscoped = Node(role:"AXGroup",label:"private",classes:["session-row"],children:[side])
        check(sample("Claude",[unscoped]).state == .unavailable, "ignore unscoped session titles")
        let resetOnly = panel(["每周额度 重置时间 2027-02-01 16:00"])
        check(resetOnly.count == 1 && resetOnly.first?.window.remainingPercent == nil &&
              resetOnly.first?.window.resetsAt != nil, "independent reset without remaining value")
        check(forbiddenReads == 0, "never read titles or arbitrary text")
        print("Cloud status checks", checks, "failures", failures.count)
        if !failures.isEmpty {
            print(failures)
            throw NSError(domain: "CloudStatusTests", code: failures.count)
        }
    }
}
