import Foundation

/// What the Set Up Keynod window says about this Mac. Read from the file system every time the
/// window looks, never remembered, so a step can't claim to be done when it isn't.
///
/// Nothing here runs a program (the user's shell included), uses the network, or writes anything
/// except Keynod's own link. Foundation only, so unit tests compile it directly.
///
/// The `keynod` command: a link in `~/.local/bin` to this app's binary, the one `make link` makes.
enum CommandLink {
    enum State: Equatable {
        /// This path leads to this very app.
        case linked(String)
        case missing
        /// A link to a Keynod that isn't this one (another copy, or one that was deleted).
        case otherCopy(String)
        /// Something Keynod didn't make. It is never touched.
        case taken
        /// Opened from the disk image, or from the hidden copy macOS runs a downloaded app from
        /// until it is moved: a link to either would stop working.
        case notInApplications
    }

    enum Problem: Error, CustomStringConvertible {
        case notInApplications
        case taken(String)

        var description: String {
            switch self {
            case .notInApplications: "Move Keynod to Applications and open it from there first."
            case .taken(let path): "\(path) exists and isn't a link to Keynod, so Keynod left it alone."
            }
        }
    }

    static func path(name: String, home: String) -> String { home + "/.local/bin/" + name }

    /// `elsewhere`: other folders where someone may have put the link.
    static func state(name: String, executable: String?, home: String,
                      elsewhere: [String] = ["/opt/homebrew/bin", "/usr/local/bin"]) -> State {
        guard let executable, !executable.hasPrefix("/Volumes/"), !executable.contains("/AppTranslocation/") else {
            return .notInApplications
        }
        let own = path(name: name, home: home)
        if resolved(own) == executable { return .linked(own) }
        let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: own)
        if let destination, isKeynod(destination, like: executable) { return .otherCopy(destination) }
        if let other = elsewhere.map({ $0 + "/" + name }).first(where: { resolved($0) == executable }) {
            return .linked(other)
        }
        return destination != nil || exists(own) ? .taken : .missing
    }

    /// Makes the link, or points a link to another Keynod at this one. Anything else at that path
    /// stays as it is: `createSymbolicLink` fails when something is there.
    @discardableResult
    static func create(name: String, executable: String?, home: String,
                       elsewhere: [String] = ["/opt/homebrew/bin", "/usr/local/bin"]) throws -> String {
        let own = path(name: name, home: home)
        switch state(name: name, executable: executable, home: home, elsewhere: elsewhere) {
        case .linked(let path): return path
        case .notInApplications: throw Problem.notInApplications
        case .taken: throw Problem.taken(own)
        case .otherCopy: try FileManager.default.removeItem(atPath: own)
        case .missing:
            try FileManager.default.createDirectory(atPath: (own as NSString).deletingLastPathComponent,
                                                    withIntermediateDirectories: true)
        }
        try FileManager.default.createSymbolicLink(atPath: own, withDestinationPath: executable ?? "")
        return own
    }

    /// `…/<anything>.app/Contents/MacOS/<this app's binary name>`.
    private static func isKeynod(_ destination: String, like executable: String) -> Bool {
        let parts = destination.split(separator: "/").map(String.init)
        guard destination.hasPrefix("/"), parts.count >= 4 else { return false }
        return parts.last == (executable as NSString).lastPathComponent
            && parts[parts.count - 2] == "MacOS" && parts[parts.count - 3] == "Contents"
            && parts[parts.count - 4].hasSuffix(".app")
    }

    private static func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    private static func resolved(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }
}

/// Whether a new terminal finds commands in a folder. An app doesn't see the terminal's `PATH`,
/// so this reads the files that make it. It doesn't run the shell to ask: that would run whatever
/// is in the user's startup files. A `PATH` built in a way it doesn't recognise counts as "not
/// found", which only means the window shows one line too many.
enum ShellPath {
    /// Startup files, relative to the home folder.
    static func startupFiles(shell: String) -> [String] {
        switch (shell as NSString).lastPathComponent {
        case "bash": [".bash_profile", ".bash_login", ".profile", ".bashrc"]
        case "fish": [".config/fish/config.fish", ".config/fish/fish_variables"]
        default: [".zshenv", ".zprofile", ".zshrc", ".zlogin"]
        }
    }

    static func includes(_ folder: String, shell: String, home: String, systemFolder: String = "/etc") -> Bool {
        let extra = (try? FileManager.default.contentsOfDirectory(atPath: systemFolder + "/paths.d")) ?? []
        let system = [systemFolder + "/paths"] + extra.map { systemFolder + "/paths.d/" + $0 }
        if system.contains(where: { lines($0).contains(folder) }) { return true }
        return startupFiles(shell: shell).contains { file in
            lines(home + "/" + file).contains { names(folder, in: $0, home: home) }
        }
    }

    /// The line to paste in a terminal. The user runs it; Keynod never edits these files.
    static func addLine(shell: String) -> String {
        switch (shell as NSString).lastPathComponent {
        case "bash": #"echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.bash_profile"#
        case "fish": "fish_add_path ~/.local/bin"
        default: #"echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc"#
        }
    }

    /// The folder itself, not something inside it (`alias x=~/.local/bin/x` puts nothing on
    /// `PATH`), except the `env` file some installers write to `~/.local/bin` to be sourced.
    private static func names(_ folder: String, in line: String, home: String) -> Bool {
        guard !line.hasPrefix("#") else { return false }
        if folder == "/opt/homebrew/bin", line.contains("brew shellenv") { return true }
        var spellings = [folder]
        if folder.hasPrefix(home + "/") {
            let rest = folder.dropFirst(home.count)
            spellings += ["~", "$HOME", "${HOME}"].map { $0 + rest }
        }
        return spellings.contains { spelling in
            line.components(separatedBy: spelling).dropFirst().contains { after in
                let next = after.hasPrefix("/") ? after.dropFirst() : after[...]
                guard let first = next.first else { return true }
                return ":\"' \t);\\".contains(first) || next == "env" || next.hasPrefix("env\"")
            }
        }
    }

    private static func lines(_ path: String) -> [String] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

/// The throwaway secret of the "Try it" step. Its value is made up on the spot and opens nothing.
enum TestSecret {
    static let title = "Keynod test"
    static let fieldLabel = "Key"
    static let reference = title + "/" + fieldLabel

    static func value() -> String {
        "keynod-test-" + String((0..<20).map { _ in "abcdefghijkmnpqrstuvwxyz23456789".randomElement()! })
    }

    static func matches(_ secret: Secret) -> Bool {
        secret.title == title && secret.fields.count == 1
            && secret.fields[0].label == fieldLabel && secret.fields[0].concealed
    }

    static func command(keynod: String) -> String {
        "\(keynod) run --env DEMO=\"\(reference)\" -- printenv DEMO | cat"
    }

    /// Approved at least once (since this copy of the test secret was made, when there is one).
    /// Recent Approvals knows that a run was approved, not what the command then printed.
    static func tried(_ records: [ApprovalRecord], since date: Date?) -> Bool {
        records.contains {
            $0.kind == .run && $0.decision == .approved && $0.items.contains(reference)
                && $0.date >= date ?? .distantPast
        }
    }
}

/// How agents are told about Keynod, and whether they were, as far as their settings files say.
enum AgentSetup {
    static let pluginCommands = """
    claude plugin marketplace add OnurrUgur/keynod
    claude plugin install keynod@keynod
    """

    static func mcpCommand(keynod: String) -> String { "claude mcp add --scope user keynod -- \(keynod) mcp" }

    /// The block for `AGENTS.md`; the README has the same one (a test compares them).
    static let instructions = """
    ## Secrets (Keynod)
    - API keys and credentials live in Keynod. Run `keynod list` to see what exists: names, field labels and non-secret values only.
    - Use a secret without reading it: `keynod run --env VAR="<secret>/<field>" -- <command>`, or write it to a git-ignored file with `keynod inject "<secret>/<field>" --to <path>`. The user approves each use with Touch ID.
    - Never print or read secret values, never use `keynod get`, and never paste a key into the chat or a file that is committed.
    - If more than one secret could fit, ask the user which one. If none does, run `keynod secret request --title "<Service>" --reason "<why>"`: the user types the key into a Keynod window, or declines. Give that command 10 minutes.
    """

    /// Claude Code lists the plugins that are on in its user settings.
    static func hasPlugin(home: String) -> Bool {
        let plugins = json(home + "/.claude/settings.json")?["enabledPlugins"] as? [String: Any]
        return plugins?["keynod@keynod"] as? Bool == true
    }

    /// `claude mcp add --scope user` writes to `~/.claude.json`. Project-only servers aren't looked for.
    static func hasMCPServer(home: String) -> Bool {
        let servers = json(home + "/.claude.json")?["mcpServers"] as? [String: Any] ?? [:]
        return servers.values.contains { server in
            guard let server = server as? [String: Any], let command = server["command"] as? String else { return false }
            return (command as NSString).lastPathComponent == "keynod" && (server["args"] as? [String])?.first == "mcp"
        }
    }

    /// The files Codex and Gemini read in every project. A project's own `AGENTS.md` can't be seen from here.
    static func hasInstructions(home: String) -> Bool {
        ["/.codex/AGENTS.md", "/.gemini/GEMINI.md"].contains { file in
            (try? String(contentsOfFile: home + file, encoding: .utf8))?.contains("keynod run") == true
        }
    }

    private static func json(_ path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}
