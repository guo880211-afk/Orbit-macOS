import Darwin
import Foundation

/// Bounded handoff of aggregate counts only. The receiver validates identity and freshness.
struct MonitorChannel {
    private let home: String
    private let file = "status-v1.json"
    private let limit = 32 * 1024

    init(home: String = NSHomeDirectory()) {
        self.home = home
    }

    // Pin each directory for the next lookup. Never repair existing modes or follow links.
    private func openDirectory(create: Bool) throws -> Int32 {
        guard home.hasPrefix("/"), !home.utf8.contains(0) else { throw POSIXError(.EINVAL) }
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NONBLOCK
        var fd = open(home, flags | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw POSIXError(.EACCES) }
        do {
            let leaf = "com.yuan.OrbitMonitor"
            for part in ["Library", "Application Support", leaf] {
                var info = stat()
                guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o022 == 0 else {
                    throw POSIXError(.EACCES)
                }
                var next = openat(fd, part, flags | O_NOFOLLOW)
                if next < 0, errno == ENOENT, create {
                    guard mkdirat(fd, part, 0o700) == 0 || errno == EEXIST else { throw POSIXError(.EACCES) }
                    next = openat(fd, part, flags | O_NOFOLLOW)
                }
                guard next >= 0 else { throw POSIXError(.EACCES) }
                close(fd)
                fd = next
            }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o7777 == 0o700 else {
                throw POSIXError(.EACCES)
            }
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    private func valid(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_mode & 0o7777 == 0o600 &&
        info.st_uid == geteuid() && info.st_nlink == 1 && info.st_size > 0 && info.st_size <= limit
    }

    private func matches(_ fd: Int32, _ expected: stat) -> Bool {
        var info = stat()
        return fstat(fd, &info) == 0 && valid(info) && info.st_ino == expected.st_ino &&
            info.st_dev == expected.st_dev && info.st_size == expected.st_size &&
            info.st_mtimespec.tv_sec == expected.st_mtimespec.tv_sec &&
            info.st_mtimespec.tv_nsec == expected.st_mtimespec.tv_nsec
    }

    func read() -> Data? {
        guard let dir = try? openDirectory(create: false) else { return nil }
        defer { close(dir) }
        // A publisher may replace the inode between lookup, open and read.
        // Retry just these races, with a strict bound even under constant churn.
        for _ in 0..<3 {
            var info = stat()
            guard fstatat(dir, file, &info, AT_SYMLINK_NOFOLLOW) == 0, valid(info) else { return nil }
            let fd = openat(dir, file, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            guard matches(fd, info) else { continue }
            var data = Data(count: Int(info.st_size))
            let count = data.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            guard count == data.count, matches(fd, info) else { continue }
            return data
        }
        return nil
    }

    func write(_ data: Data) throws {
        guard !data.isEmpty, data.count <= limit else { throw POSIXError(.EINVAL) }
        let dir = try openDirectory(create: true)
        defer { close(dir) }
        let name = "." + UUID().uuidString + ".tmp"
        let fd = openat(dir, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw POSIXError(.EACCES) }
        defer { close(fd) }
        var published = false
        defer { if !published { unlinkat(dir, name, 0) } }
        let count = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        guard count == data.count else { throw POSIXError(.EIO) }
        var info = stat()
        let found = fstatat(dir, file, &info, AT_SYMLINK_NOFOLLOW)
        guard found == 0 ? valid(info) : errno == ENOENT else { throw POSIXError(.EACCES) }
        guard fstatat(dir, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_size == count,
              matches(fd, info), renameat(dir, name, dir, file) == 0 else { throw POSIXError(.EIO) }
        published = true
    }

    func clear() {
        guard let dir = try? openDirectory(create: false) else { return }
        defer { close(dir) }
        var info = stat()
        if fstatat(dir, file, &info, AT_SYMLINK_NOFOLLOW) == 0, valid(info) {
            unlinkat(dir, file, 0)
        }
    }
}
