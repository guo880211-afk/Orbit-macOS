import Foundation
import CryptoKit

// grok cloud list emits one object per line, and no bytes for an empty result.
// Ignore user content, repository details, subagents and sources we cannot attribute.
struct GrokCloud: Equatable, Sendable {
    var build = 0
    var bot = 0

    static func parse(_ output: String) -> GrokCloud? {
        struct Job: Decodable {
            let bcId, status, source: String
            let isKilled, isArchived: Bool
        }
        let decoder = JSONDecoder()
        var seen = Set<String>()
        var result = GrokCloud()
        for line in output.split(whereSeparator: \.isNewline) {
            guard let job = try? decoder.decode(Job.self, from: Data(line.utf8)),
                  !job.bcId.isEmpty, job.bcId.utf8.count < 256 else { return nil }
            guard job.status.uppercased() == "RUNNING", !job.isKilled, !job.isArchived,
                  seen.insert(job.bcId).inserted else { continue }
            switch job.source.uppercased() {
            case "GROK_BOT", "MAIN_BOT": result.bot += 1
            case "GLASS", "EDITOR", "CLI", "WEBSITE", "IOS_APP", "ANDROID_APP": result.build += 1
            default: continue
            }
        }
        return result
    }
}

// Keep network and signature verification off the two-second local sampler.
// Only immutable counts cross queues. A failed refresh immediately clears old lights.
final class CloudPoller<Value: Sendable>: @unchecked Sendable {
    private let fetch: @Sendable () -> Value?
    private let active: @Sendable (Value) -> Bool

    init(fetch: @escaping @Sendable () -> Value?, active: @escaping @Sendable (Value) -> Bool) {
        self.fetch = fetch
        self.active = active
    }

    private let lock = NSLock()
    private var sampled: Date?
    private var result: Value?
    private var inFlight = false
    private var generation = 0
    private var next = Date.distantPast

    func read(enabled: Bool, now: Date) -> Value? {
        lock.lock()
        defer { lock.unlock() }
        guard enabled else {
            if result != nil || inFlight || next != .distantPast {
                generation += 1
                result = nil
                sampled = nil
                next = .distantPast
            }
            return nil
        }
        if !inFlight && (now >= next || now < (sampled ?? .distantPast)) {
            inFlight = true
            let token = generation
            DispatchQueue.global(qos: .utility).async { [self] in
                let latest = fetch()
                lock.lock()
                defer { lock.unlock() }
                inFlight = false
                guard token == generation else { return }
                result = latest
                let finished = Date()
                sampled = finished
                let delay: TimeInterval = latest.map { active($0) ? 10 : 25 } ?? 90
                next = finished.addingTimeInterval(delay)
            }
        }
        guard let sampled, (0...40).contains(now.timeIntervalSince(sampled)) else { return nil }
        return result
    }

    func refresh() {
        lock.lock()
        next = .distantPast
        lock.unlock()
    }
}

struct CopilotCloud: Equatable, Sendable {
    var count = 0
    static let name = "GitHub Copilot"
    static let identityKey = "Orbit.approvedGitHubCLI"

    static func parse(_ output: String) -> CopilotCloud? {
        struct List: Decodable {
            struct Item: Decodable {
                let id, state: String
                let archived_at: String?
            }
            let tasks: [Item]
        }
        guard let page = try? JSONDecoder().decode(List.self, from: Data(output.utf8)),
              page.tasks.count <= 100 else { return nil }
        let running = page.tasks.filter { !$0.id.isEmpty && $0.state == "in_progress" && $0.archived_at == nil }
        return CopilotCloud(count: Set(running.map(\.id)).count)
    }

    // Homebrew gh has an ad-hoc signature. Confirm the particular binary in Orbit
    // before the first run, and require approval again after it changes.
    static func executable() -> URL? {
        for prefix in ["/opt/homebrew", "/usr/local"] {
            let url = URL(fileURLWithPath: prefix + "/bin/gh").resolvingSymlinksInPath()
            let root = prefix + "/Cellar/gh/"
            guard url.path.hasPrefix(root), url.path.hasSuffix("/bin/gh"),
                  url.path.dropFirst(root.count).split(separator: "/").count == 3,
                  FileManager.default.isExecutableFile(atPath: url.path),
                  let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  let mode = attrs[.posixPermissions] as? Int, mode & 0o022 == 0,
                  let owner = attrs[.ownerAccountID] as? Int, owner == 0 || owner == Int(geteuid()),
                  let size = attrs[.size] as? Int, (1...200_000_000).contains(size) else { continue }
            return url
        }
        return nil
    }

    static func identity(_ url: URL) -> Data? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return Data(SHA256.hash(data: data))
    }
}
