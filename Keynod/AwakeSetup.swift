import Foundation

/// Adds the sudoers rule for a closed lid, after macOS has asked for an administrator's password in its own dialog.
/// Keynod never sees the password.
///
/// It is Keynod's own program, started as `Keynod --awake-setup`: the dialog blocks whoever asks for it, and the
/// right that comes with the password is gone with this process. It takes nothing from whoever starts it, so
/// all it can ever do is add the one rule for the account it runs as.
enum AwakeSetup {
    static let argument = "--awake-setup"
    private static let prompt = "Keynod needs this once, to keep your Mac awake with the lid closed. After that, your account can turn this one sleep setting on and off without a password, and nothing else."

    /// Shows the dialog and never returns. Ends well only when the rule was added.
    static func run() -> Never {
        // Keynod is gone, or doesn't need this any more: the dialog closes with this process.
        Thread.detachNewThread {
            var byte: UInt8 = 0
            while true {
                let count = read(STDIN_FILENO, &byte, 1)
                if count == 0 || count < 0 && errno != EINTR { exit(2) }
            }
        }
        let user = getpwuid(getuid()).map { String(cString: $0.pointee.pw_name) } ?? ""
        // No quotation mark or backslash gets into the script, so it needs no escaping here.
        let script = StayAwake.setupScript(user: user, id: getuid())
        var error: NSDictionary?
        NSAppleScript(source: "do shell script \"\(script)\" with prompt \"\(prompt)\" with administrator privileges")?
            .executeAndReturnError(&error)
        if let error { NSLog("%@", "Keynod stay awake: the setup wasn't done: \(error[NSAppleScript.errorMessage] ?? error)") }
        exit(error == nil ? 0 : 1)
    }

    /// `answer` gets whether the rule was added, on any thread. The result closes the dialog.
    static func ask(_ answer: @escaping (Bool) -> Void) -> () -> Void {
        let process = Process(), input = Pipe()
        process.executableURL = Bundle.main.executableURL
        process.arguments = [argument]
        process.environment = [:]
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        // No other child may keep this end open: closing it is how the dialog is taken back.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
        process.terminationHandler = { answer($0.terminationReason == .exit && $0.terminationStatus == 0) }
        do { try process.run() } catch {
            NSLog("%@", "Keynod stay awake: could not ask for the setup: \(error)")
            answer(false)
        }
        try? input.fileHandleForReading.close()
        return { try? input.fileHandleForWriting.close() }
    }
}
