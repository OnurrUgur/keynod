import Foundation

/// A small file that says "Keynod turned sleep off". It is on disk before sleep is turned off, and goes
/// only after sleep is known to be back on, so whatever happens in between the next start knows what to undo.
///
/// Only its existence counts: a damaged one is still ours. It is not a session to go on with. Any
/// process of the user can write it, and all it can do is make Keynod turn normal sleep back on.
protocol AwakeMark: AnyObject {
    var exists: Bool { get }
    func place() throws
    func remove()
}

final class AwakeMarkFile: AwakeMark {
    static let fileName = "stay-awake.json"

    private let path: String
    private let folder: String

    init(folder: URL) {
        self.folder = folder.path
        path = folder.appendingPathComponent(Self.fileName).path
    }

    var exists: Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    func place() throws {
        let text = "{\"sleepOffSince\":\(Int(Date().timeIntervalSince1970))}\n"
        let file = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw Self.failure() }
        defer { close(file) }
        guard text.withCString({ write(file, $0, strlen($0)) }) == text.utf8.count, Self.flush(file) else {
            throw Self.failure()
        }
        flushFolder()
    }

    func remove() {
        if unlink(path) != 0, errno != ENOENT {
            NSLog("%@", "Keynod stay awake: could not remove \(path): \(String(cString: strerror(errno)))")
        }
        flushFolder()
    }

    private func flushFolder() {
        let fd = open(folder, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        _ = Self.flush(fd)
        close(fd)
    }

    /// Through the drive's own cache: this has to survive a power cut.
    private static func flush(_ fd: Int32) -> Bool {
        #if os(macOS)
        if fcntl(fd, F_FULLFSYNC) == 0 { return true }
        #endif
        return fsync(fd) == 0
    }

    private static func failure() -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
}
