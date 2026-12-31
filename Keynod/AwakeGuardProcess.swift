import Foundation

/// Keynod's end of a running `AwakeGuard`. Tests use a stand-in.
protocol AwakeGuardLink: AnyObject {
    func send(_ message: AwakeGuard.Message)
    /// Blocks until the guard says that nothing of the session is left on, for quitting. False when it says that it didn't work, or nothing in time.
    func waitUntilOver(_ timeout: TimeInterval) -> Bool
    /// For one that hangs.
    func kill()
}

final class AwakeGuardProcess: AwakeGuardLink {
    private let process = Process()
    private let toGuard = Pipe()
    private let fromGuard = Pipe()
    private let over = Over()

    /// The guard's last word: true once it said that sleep is on, false when it is gone without that.
    private final class Over {
        private let condition = NSCondition()
        private var value: Bool?
        /// The last try didn't work. The guard goes on trying, so this isn't its last word.
        private var isStuck = false

        func set(_ new: Bool) {
            condition.lock()
            if value == nil { value = new }
            condition.broadcast()
            condition.unlock()
        }

        func setStuck(_ new: Bool) {
            condition.lock()
            isStuck = new
            condition.broadcast()
            condition.unlock()
        }

        func wait(until end: Date) -> Bool {
            condition.lock()
            defer { condition.unlock() }
            while value == nil, !isStuck, condition.wait(until: end) {}
            return value ?? false
        }
    }

    /// `onEvent` runs on a thread of its own, with nil once the guard is gone.
    init(executable: URL, environment: [String: String] = [:], onEvent: @escaping (AwakeGuard.Event?) -> Void) throws {
        process.executableURL = executable
        process.arguments = [AwakeGuard.argument]
        process.environment = environment
        process.standardInput = toGuard
        process.standardOutput = fromGuard
        process.standardError = FileHandle.nullDevice
        // The guard hears that Keynod is gone when this end closes, so no other child may keep a copy.
        for handle in [toGuard.fileHandleForWriting, fromGuard.fileHandleForReading] {
            _ = fcntl(handle.fileDescriptor, F_SETFD, FD_CLOEXEC)
        }
        #if os(macOS)
        _ = fcntl(toGuard.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        #endif
        try process.run()
        try? toGuard.fileHandleForReading.close()
        try? fromGuard.fileHandleForWriting.close()

        let input = fromGuard.fileHandleForReading, over = over
        let reader = Thread {
            var lines = AwakeGuardLines()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = read(input.fileDescriptor, &buffer, buffer.count)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { break }
                for line in lines.add(buffer.prefix(count)) {
                    guard let event = try? JSONDecoder().decode(AwakeGuard.Event.self, from: line) else { continue }
                    if event.isOver { over.set(true) }
                    if case .stuck = event { over.setStuck(true) }
                    onEvent(event)
                }
            }
            over.set(false)
            onEvent(nil)
        }
        reader.name = "Keynod awake guard"
        reader.start()
    }

    /// A guard that nobody listens to any more has to turn sleep back on.
    deinit { try? toGuard.fileHandleForWriting.close() }

    func send(_ message: AwakeGuard.Message) {
        guard var line = try? JSONEncoder().encode(message) else { return }
        switch message {
        case .stop, .restore: over.setStuck(false) // The guard tries again and says what comes of it.
        case .start, .change, .check, .skipSleep: break
        }
        line.append(0x0A)
        let fd = toGuard.fileHandleForWriting.fileDescriptor
        _ = line.withUnsafeBytes { write(fd, $0.baseAddress!, $0.count) }
    }

    func waitUntilOver(_ timeout: TimeInterval) -> Bool { over.wait(until: Date().addingTimeInterval(timeout)) }

    func kill() {
        guard process.isRunning else { return }
        _ = Foundation.kill(process.processIdentifier, SIGKILL)
    }
}

extension AwakeGuard.Event {
    /// Nothing of this session is left on.
    var isOver: Bool {
        switch self {
        case .off, .notStarted, .ready: true
        case .on, .stuck: false
        }
    }
}
