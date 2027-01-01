import Foundation

enum MonitorProtocolTests {
    static func run() throws {
        let now = Date()
        typealias Report = MonitorReport
        let bot = Report.Entry(name: "Grok Bot", pid: 99, sample: CloudSample(state: .working(2)))
        let percent = ProviderWindow(label: "周", window: .init(minutes: 10080, remainingPercent: 45, resetsAt: nil), sampledAt: now)
        var n = 0
        func check(_ ok: Bool) {
            n += 1
            precondition(ok, "Invalid monitor report result \(n)")
        }
        func decoded(_ entries: [Report.Entry], age: Double = 0, version: Int = 1, expected: Int32 = 7) throws -> Report? {
            let report = Report(version: version, monitorPID: 7, sampledAt: now.addingTimeInterval(-age), entries: entries)
            return Report.decode(try JSONEncoder().encode(report), now: now, monitorPID: expected)
        }
        func row(_ state: GrokBotState, _ quotas: [ProviderWindow] = []) -> Report.Entry {
            .init(name: "WorkBuddy", pid: 98, sample: .init(state: state, quotas: quotas))
        }
        let report = try decoded([bot, row(.unavailable, [percent])])
        check(report?.sample(for: "Grok Bot", pid: 99).state == .working(2))
        check(report?.sample(for: "Grok Bot", pid: 97).state == .monitorOffline)
        check(report?.sample(for: "Claude", pid: 99).state == .monitorOffline)
        check(report?.sample(for: "WorkBuddy", pid: 98).quotas == [percent])
        check(try decoded([bot], age: 6.1) == nil)
        check(try decoded([bot], age: -1.1) == nil)
        check(try decoded([bot], version: 2) == nil)
        check(try decoded([bot], expected: 8) == nil)
        check(try decoded([bot,bot]) == nil)
        check(try decoded([row(.working(0))]) == nil)
        check(try decoded([row(.working(129))]) == nil)
        check(try decoded([row(.disabled, [percent])]) == nil)
        check(try decoded([row(.excessAccess, [percent])]) == nil)
        check(try decoded([row(.needsAccess, [percent])]) == nil)
        check(try decoded([row(.idle, [.init(label:"伪造", window:percent.window, sampledAt:now)])]) == nil)
        check(try decoded([row(.idle, [.init(label:"周", window:.init(minutes: .max, remainingPercent: 30, resetsAt:nil), sampledAt:now)])]) == nil)
        check(try decoded([row(.idle, [.init(label:"积分", window:.init(minutes:0,remainingPercent:nil,resetsAt:nil), sampledAt:now,balance:"secret")])]) == nil)
        check(try decoded([row(.disabled)])?.sample(for:"WorkBuddy", pid:98).state == .disabled)
        check(try decoded([.init(name:"Grok Build",pid:99,sample:bot.sample)]) == nil)
        check(Report.decode(Data(repeating: 0, count: 32769), now:now, monitorPID:7) == nil)
        print("MonitorProtocolTests: \(n) passed")
    }
}
