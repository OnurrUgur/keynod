import Foundation

/// Locks the screen at once, as Lock Screen in the Apple menu does, whatever the settings say about when to ask for the password.
enum ScreenLock {
    /// False when it could only turn the display off, which locks as the user has set it.
    @discardableResult static func lock() -> Bool {
        Try.note("locks")
        if Try.read("lock") == "log" { return true }
        guard !lockNow() else { return true }
        NSLog("Keynod: couldn\u{2019}t lock the screen directly, turning the display off instead")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["displaysleepnow"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { NSLog("%@", "Keynod: could not turn the display off: \(error)") }
        return false
    }

    /// A private function of macOS (see SECURITY.md, "Known limitations").
    private static func lockNow() -> Bool {
        guard let library = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY) else {
            return false
        }
        defer { dlclose(library) }
        guard let symbol = dlsym(library, "SACLockScreenImmediate") else { return false }
        typealias LockScreen = @convention(c) () -> Int32
        return unsafeBitCast(symbol, to: LockScreen.self)() == 0
    }
}
