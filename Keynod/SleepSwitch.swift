import Foundation
#if canImport(IOKit)
import IOKit
#endif

/// macOS's one switch against every kind of sleep, a closed lid included (`pmset -a disablesleep`).
///
/// It has one value for the whole Mac and no owner, it is saved to disk and set again at the next
/// start-up, and while it is on macOS also skips the sleep it would otherwise force on a low battery
/// or a hot Mac. So whoever turns sleep off must be sure to turn it back on (see `AwakeGuard`).
protocol SleepSwitch: AnyObject {
    /// The value the kernel uses now. Nil when it can't be read, which proves nothing either way.
    var isSleepOff: Bool? { get }
    /// `done` only means that the command ended well: the new value arrives a moment later.
    func setSleepOff(_ off: Bool) -> SleepSwitchResult
    /// A command that took too long is still running and may change the value later.
    var hasUnfinishedCommand: Bool { get }
    /// The lid is closed and nothing (such as an external display) normally keeps this Mac awake then.
    var closedLidWantsSleep: Bool { get }
    @discardableResult func sleepNow() -> Bool
}

enum SleepSwitchResult: Equatable {
    case done
    /// `sudo` asked for a password: the rule from `StayAwake.setupCommand` is missing.
    case refused
    case failed
}

#if os(macOS)
/// The real one. Runs nothing but the two commands the sudoers rule names, and `pmset sleepnow`.
final class SystemSleepSwitch: SleepSwitch {
    /// `sudo` runs as root, so a hung one can't be ended from here, only waited for.
    private static let timeout: TimeInterval = 10

    private let lock = NSLock()
    private var running = 0

    var hasUnfinishedCommand: Bool { lock.withLock { running > 0 } }

    /// The kernel's own value. `pmset -g` prints the saved one, and leaves the line out until it was set once.
    var isSleepOff: Bool? {
        guard let root = Self.rootDomain() else { return nil }
        defer { IOObjectRelease(root) }
        guard let value = Self.property("SleepDisabled", of: root) else { return false }
        return value as? Bool
    }

    var closedLidWantsSleep: Bool {
        guard let root = Self.rootDomain() else { return false }
        defer { IOObjectRelease(root) }
        return Self.property("AppleClamshellState", of: root) as? Bool == true
            && Self.property("AppleClamshellCausesSleep", of: root) as? Bool == true
    }

    /// A Mac without a lid never had one to report. When macOS doesn't say, assume there is one.
    static var hasLid: Bool {
        guard let root = rootDomain() else { return true }
        defer { IOObjectRelease(root) }
        return property("AppleClamshellState", of: root) != nil
    }

    static var isLidClosed: Bool {
        guard let root = rootDomain() else { return false }
        defer { IOObjectRelease(root) }
        return property("AppleClamshellState", of: root) as? Bool == true
    }

    func setSleepOff(_ off: Bool) -> SleepSwitchResult {
        switch run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", off ? "1" : "0"]) {
        case 0: .done
        case 1: .refused // sudo's own exit code; pmset uses others
        default: .failed
        }
    }

    func sleepNow() -> Bool { run("/usr/bin/pmset", ["sleepnow"]) == 0 }

    /// The exit code, or nil when it couldn't start or is still running.
    private func run(_ path: String, _ arguments: [String]) -> Int32? {
        let process = Process(), ended = DispatchSemaphore(value: 0)
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"]
        // Never the guard's own pipes to the app.
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [self] _ in
            lock.withLock { running -= 1 }
            ended.signal()
        }
        // Commands that hang must not pile up.
        guard lock.withLock({ if running >= 5 { return false }; running += 1; return true }) else { return nil }
        do { try process.run() } catch {
            lock.withLock { running -= 1 }
            NSLog("%@", "Keynod stay awake: could not run \(path): \(error)")
            return nil
        }
        guard ended.wait(timeout: .now() + Self.timeout) == .success else {
            NSLog("%@", "Keynod stay awake: \(path) is taking too long")
            return nil
        }
        return process.terminationReason == .exit ? process.terminationStatus : nil
    }

    private static func rootDomain() -> io_service_t? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        return service == 0 ? nil : service
    }

    private static func property(_ name: String, of service: io_service_t) -> Any? {
        IORegistryEntryCreateCFProperty(service, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
}
#endif
