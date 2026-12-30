import Foundation

/// Where the `keynod` command (a link to this app's binary) is, for what keeps running after
/// this process ends: the hooks in Claude's settings and the `claude mcp add` line. It is in
/// `~/.local/bin` after `make install`, or wherever the person put it.
///
/// Only a link that leads to this very app is ever named: another program called `keynod`
/// earlier on `PATH` can't get into Claude's settings this way.
enum CommandPath {
    /// Where a `keynod` link is looked for, in order. An app started from the Dock has a
    /// short `PATH`, so the two folders where people often put links are always included.
    static func folders(home: String, path: String?) -> [String] {
        var seen = Set<String>()
        return ([home + "/.local/bin"] + (path ?? "").split(separator: ":").map(String.init)
            + ["/opt/homebrew/bin", "/usr/local/bin"])
            .filter { $0.hasPrefix("/") }
            .map { ($0 as NSString).standardizingPath }
            .filter { seen.insert($0).inserted }
    }

    /// The first link named `name` that leads to `executable`: in `folders`, else the path
    /// this process was started by (`startedAs`), when that is an absolute one.
    static func find(name: String, executable: String, folders: [String], startedAs: String?,
                     resolve: (String) -> String? = resolved) -> String? {
        var candidates = folders.map { $0 + "/" + name }
        if let startedAs, startedAs.hasPrefix("/"), (startedAs as NSString).lastPathComponent == name {
            candidates.append(startedAs)
        }
        return candidates.first { resolve($0) == executable }
    }

    /// The real path behind any links, or nil when nothing is there.
    static func resolved(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }

    /// The running app's own command, or nil when no link to it was found.
    static var current: String? {
        guard let executable = AppIdentity.realExecutablePath() else { return nil }
        return find(name: DevMode.commandName, executable: executable,
                    folders: folders(home: NSHomeDirectory(), path: ProcessInfo.processInfo.environment["PATH"]),
                    startedAs: CommandLine.arguments.first)
    }

    /// What to do when there is no link, whichever way the app was installed. `ln` without `-f`: a file or
    /// link that is there already stays, and `-n` keeps it from following a link to a folder.
    static func howToLink(name: String = DevMode.commandName, executable: String?) -> String {
        guard let executable, !executable.hasPrefix("/Volumes/"), !executable.contains("/AppTranslocation/") else {
            return "move Keynod to Applications and open it from there first"
        }
        return "link it first: `mkdir -p ~/.local/bin && ln -sn \(ClaudeHooks.shellQuoted(executable)) ~/.local/bin/\(name)`"
    }

    /// For a line to paste: the home folder as `~`, unless the path needs quotes.
    static func forShell(_ path: String, home: String = NSHomeDirectory()) -> String {
        let quoted = ClaudeHooks.shellQuoted(path)
        guard quoted == path, path.hasPrefix(home + "/") else { return quoted }
        return "~" + path.dropFirst(home.count)
    }
}
