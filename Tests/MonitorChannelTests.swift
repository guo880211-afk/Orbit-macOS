import Darwin
import Foundation

enum MonitorChannelTests {
    private struct Failure: Error { let name: String }

    static func run() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("orbit-channel-" + UUID().uuidString)
        try fm.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: home) }
        guard let canonical = realpath(home.path, nil) else { throw Failure(name: "temporary path") }
        defer { free(canonical) }
        let channel = MonitorChannel(home: String(cString: canonical))
        let base = home.appendingPathComponent("Library/Application Support")
        let folder = base.appendingPathComponent("com.yuan.OrbitMonitor")
        let target = folder.appendingPathComponent("status-v1.json")
        var checks = 0
        func check(_ condition: Bool, _ name: String) throws {
            guard condition else { throw Failure(name: name) }
            checks += 1
        }
        func mode(_ path: URL) throws -> Int? {
            try fm.attributesOfItem(atPath: path.path)[.posixPermissions] as? Int
        }
        func refused(_ data: Data) -> Bool {
            do { try channel.write(data); return false }
            catch { return true }
        }
        let first = Data(#"{"count":2}"#.utf8)
        let second = Data(#"{"count":0}"#.utf8)
        try check(channel.read() == nil, "empty channel")
        channel.clear()
        try check(!fm.fileExists(atPath: home.appendingPathComponent("Library").path), "read/clear never create")
        try check(refused(Data()), "empty status")
        try channel.write(first)
        try check(channel.read() == first, "initial snapshot")
        try check(try mode(folder) == 0o700, "private folder")
        try check(try mode(target) == 0o600, "private file")
        let handle = try FileHandle(forReadingFrom: target)
        defer { try? handle.close() }
        try channel.write(second)
        try check(try handle.readToEnd() == first, "open reader sees original complete file")
        try check(channel.read() == second, "new reader sees atomic replacement")
        let max = Data(repeating: 48, count: 32768)
        try channel.write(max)
        try check(channel.read() == max, "32 KiB accepted")
        try check(refused(max + Data([1])) && channel.read() == max, "oversized update leaves previous data intact")
        try check(try fm.contentsOfDirectory(atPath: folder.path) == ["status-v1.json"], "no staging file remains")
        channel.clear()
        try check(!fm.fileExists(atPath: target.path) && channel.read() == nil, "clear")
        let other = home.appendingPathComponent("other")
        try first.write(to: other)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: other.path)
        try fm.createSymbolicLink(at: target, withDestinationURL: other)
        try check(channel.read() == nil && refused(second), "symlink file rejected")
        channel.clear()
        try check(try fm.destinationOfSymbolicLink(atPath: target.path) == other.path, "clear skips symlink")
        try fm.removeItem(at: target)
        try fm.linkItem(at: other, to: target)
        try check(channel.read() == nil && refused(second), "hard link rejected")
        channel.clear()
        try check(fm.fileExists(atPath: target.path), "clear skips hard link")
        try check(try Data(contentsOf: other) == first, "foreign file unchanged")
        try fm.removeItem(at: target)
        try check(mkfifo(target.path, 0o600) == 0, "create fixture FIFO")
        try check(channel.read() == nil && refused(second), "reject FIFO without waiting")
        channel.clear()
        try check(fm.fileExists(atPath: target.path), "clear skips FIFO")
        try fm.removeItem(at: target)
        try first.write(to: target)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target.path)
        try check(channel.read() == nil && refused(second), "world-readable status rejected")
        try (max + Data([2])).write(to: target)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        try check(channel.read() == nil && refused(second), "oversized status rejected before allocation")
        try fm.removeItem(at: target)
        try channel.write(first)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        try check(channel.read() == nil && refused(second), "loose folder rejected")
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let moved = home.appendingPathComponent("moved")
        try fm.moveItem(at: folder, to: moved)
        try fm.createSymbolicLink(at: folder, withDestinationURL: moved)
        try check(channel.read() == nil && refused(second), "symlink folder rejected")
        channel.clear()
        try fm.removeItem(at: folder)
        try fm.moveItem(at: moved, to: folder)
        try fm.moveItem(at: base, to: moved)
        try fm.createSymbolicLink(at: base, withDestinationURL: moved)
        try check(channel.read() == nil && refused(second), "symlink ancestor rejected")
        channel.clear()
        try fm.removeItem(at: base)
        try fm.moveItem(at: moved, to: base)
        try check(channel.read() == first, "links never modified their destinations")
        try fm.setAttributes([.posixPermissions: 0o777], ofItemAtPath: base.path)
        try check(channel.read() == nil && refused(second), "writable ancestor rejected")
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: base.path)
        let alias = home.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: home)
        let linked = MonitorChannel(home: String(cString: canonical) + "/alias")
        try check(linked.read() == nil, "symlink home rejected")
        linked.clear()
        try check(channel.read() == first, "symlink home cannot clear status")
        print("Monitor channel checks", checks)
    }
}
