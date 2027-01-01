import Foundation

struct QuotaWindow: Equatable, Sendable, Codable {
    let minutes: Int
    let remainingPercent: Int?
    let resetsAt: Date?

    func isExpired(at now: Date, sampledAt: Date) -> Bool {
        now >= (resetsAt ?? sampledAt.addingTimeInterval(TimeInterval(minutes * 60)))
    }
}

struct ProviderWindow: Equatable, Sendable, Codable {
    let label: String
    let window: QuotaWindow
    let sampledAt: Date
    var balance: String? = nil

    func isCurrent(at now: Date) -> Bool {
        guard sampledAt <= now.addingTimeInterval(2),
              window.remainingPercent != nil || window.resetsAt != nil || balance != nil else { return false }
        if let reset = window.resetsAt { return now < reset }
        return window.minutes == 0 || !window.isExpired(at: now, sampledAt: sampledAt)
    }
}

enum GrokBotState: Equatable, Sendable, Codable {
    case closed, needsAccess, unavailable, idle, disabled, excessAccess, monitorOffline, unsupported
    case working(Int)

    var notice: String? {
        switch self {
        case .needsAccess, .disabled: return "Grok Bot 侧栏未授权，可能漏报"
        case .excessAccess: return "已暂停读取，请取消整机授权"
        case .monitorOffline: return "监测组件未连接，云端状态不完整"
        case .unsupported: return "暂不支持单应用监测"
        case .unavailable: return "未读到状态，请展开 Bot 列表"
        default: return nil
        }
    }

    // Only applied to AXButtons inside the Bot list, never to a chat message.
    static func isWorking(_ label: String) -> Bool {
        let parts = label.split(whereSeparator: { $0 == "," || $0 == "，" })
        guard parts.count >= 2, let suffix = parts.last else { return false }
        return ["工作中", "working"].contains(suffix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

}

struct CloudSample: Equatable, Sendable, Codable {
    var state: GrokBotState
    var quotas: [ProviderWindow] = []
}

struct MonitorReport: Codable, Sendable {
    static let providers = ["WorkBuddy", "Claude", "Cursor", "Gemini"]
    static let apps = ["Grok Bot"] + providers
    static let bundleID = "com.yuan.OrbitMonitor"
    static let path = "/Applications/星轨监测 Orbit Monitor.app"
    static let boardPath = "/Applications/星轨 Orbit.app"
    struct Entry: Codable, Sendable {
        let name: String
        let pid: Int32
        let sample: CloudSample
    }

    var version = 1
    let monitorPID: Int32
    let sampledAt: Date
    let entries: [Entry]
}

extension GrokBotState {
    var canReportUsage: Bool {
        switch self {
        case .working, .idle, .unavailable: return true
        default: return false
        }
    }
}

extension MonitorReport {
    func sample(for name: String, pid: Int32) -> CloudSample {
        entries.first { $0.name == name && $0.pid == pid }?.sample ?? CloudSample(state: .monitorOffline)
    }

    static func decode(_ data: Data, now: Date, monitorPID: Int32) -> Self? {
        guard data.count <= 32768, monitorPID > 0, let report = try? JSONDecoder().decode(Self.self, from: data),
              report.version == 1, report.monitorPID == monitorPID,
              (-1...6).contains(now.timeIntervalSince(report.sampledAt)),
              report.entries.count <= apps.count else { return nil }
        var names = Set<String>()
        for entry in report.entries {
            let sample = entry.sample
            guard apps.contains(entry.name), names.insert(entry.name).inserted, entry.pid > 0 else { return nil }
            if case .working(let count) = sample.state, !(1...128).contains(count) { return nil }
            guard sample.quotas.isEmpty || (entry.name != "Grok Bot" && sample.state.canReportUsage &&
                   sample.quotas.count <= 27 && sample.quotas.allSatisfy({ valid($0, now: now) })) else { return nil }
        }
        return report
    }

    private static func valid(_ q: ProviderWindow, now: Date) -> Bool {
        let w = q.window
        guard (-1...8).contains(now.timeIntervalSince(q.sampledAt)),
              (0...43200).contains(w.minutes),
              w.resetsAt.map({ abs($0.timeIntervalSince(now)) < 366 * 86400 }) ?? true else { return false }
        if let value = q.balance {
            return q.label == "积分" && w.minutes == 0 && w.remainingPercent == nil &&
                value.range(of: #"^[0-9]{1,12}(?:\.[0-9]{1,3})? 积分\z"#, options: .regularExpression) != nil
        }
        guard (w.remainingPercent.map { (0...100).contains($0) } ?? (w.resetsAt != nil)) else { return false }
        switch w.minutes {
        case 10080: return q.label == "周"
        case 43200: return q.label == "月"
        case 1440: return q.label == "日"
        default: return (60..<1440).contains(w.minutes) && w.minutes % 60 == 0 && q.label == "\(w.minutes / 60) 小时"
        }
    }
}
