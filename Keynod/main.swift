import AppKit

// Invoked through a symlink named `keynod` (`keynod-dev` in a development build): act as
// the command-line client and never start the GUI directly (it connects to the running app
// over keynod.sock).
if URL(fileURLWithPath: CommandLine.arguments[0]).lastPathComponent == DevMode.commandName {
    CLI.run()
}

// Started by Keynod itself for a Stay Awake session. No app, vault, keychain or socket.
if CommandLine.arguments.dropFirst().first == AwakeGuard.argument {
    AwakeGuard.run(folder: Store.dataDir)
}

// Started by Keynod itself to ask for the closed lid's one-time setup.
if CommandLine.arguments.dropFirst().first == AwakeSetup.argument {
    AwakeSetup.run()
}

if CommandLine.arguments.contains("--try-pictures") { MainActor.assumeIsolated { Try.pictures(to: CommandLine.arguments.last!) } }

MainActor.assumeIsolated { Try.listen() }
let delegate = AppDelegate()
NSApplication.shared.delegate = delegate
NSApplication.shared.run()
