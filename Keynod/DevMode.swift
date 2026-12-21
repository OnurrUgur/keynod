import Foundation

/// A development build (`make dev`), for contributors without a paid Apple Developer account.
///
/// It is signed with any Apple ID's free Personal Team, which gets an App ID and so a keychain
/// access group: the Vault stays in the Data Protection Keychain behind Touch ID, exactly as in
/// a Team build. What is different is kept apart from the real Keynod on purpose, so a real key
/// can't end up in a development vault by mistake:
///
/// - its own bundle identifier (ending in `.dev`), so its own keychain items and access group;
/// - its own data folder (`~/Library/Application Support/Keynod Dev`), socket and lock;
/// - its own command, `keynod-dev`;
/// - it says so: in the menu bar, at every launch, in every approval of a `keynod-dev` command
///   and on every command.
///
/// It is a Debug build (it honours `KEYNOD_DATA_DIR`, see `Store.dataDirOverride`) without the
/// iPhone companion (a Personal Team has no iCloud). A build without the `DEBUG` condition
/// can't be one: the check below stops the compiler. `make dev` builds the Debug configuration.
enum DevMode {
    #if KEYNOD_DEV_MODE
    static let isOn = true
    #else
    static let isOn = false
    #endif

    /// The command (the symlink to the app's binary) that runs as the CLI.
    static var commandName: String { isOn ? "keynod-dev" : "keynod" }
    /// The data folder's name in Application Support.
    static var folderName: String { isOn ? "Keynod Dev" : "Keynod" }
    /// Prefixed to the Touch ID text of every approval a `keynod-dev` command asks for.
    static let approvalLabel = "[Keynod development build] "
    static let bundleSuffix = ".dev"

    /// Why this program can't run as a development build, or nil. A development build must have
    /// a bundle identifier of its own, so it can never share keychain items, socket or data
    /// folder with the real Keynod.
    static func problem(isOn: Bool = DevMode.isOn, bundleID: String) -> String? {
        guard isOn else { return nil }
        guard bundleID.hasSuffix(bundleSuffix), bundleID.count > bundleSuffix.count else {
            return "this development build has the bundle identifier \"\(bundleID)\"; a development build must "
                + "have its own, ending in \"\(bundleSuffix)\", so it never shares a keychain or data folder with "
                + "Keynod. Build it with `make dev`."
        }
        return nil
    }
}

#if KEYNOD_DEV_MODE && !DEBUG
#error("KEYNOD_DEV_MODE is for Debug builds only: a Release build of Keynod is never a development build")
#endif
