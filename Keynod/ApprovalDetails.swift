import Foundation
import LocalAuthentication

/// A whole request, as Keynod's own approval window shows it (`ApprovalWindow`): the command with
/// every argument, who asks, the folder, and every key by name, none of it shortened. The Touch ID
/// text has room for about 260 characters; a request that doesn't fit there is shown here instead.
/// No views here, so unit tests compile it directly.
struct ApprovalDetails: Equatable {
    /// The most a request may hold to be shown at all. More than this is not something to read
    /// before approving; a script file is.
    static let commandLimit = 8_000
    static let lineLimit = 300
    static let itemLimit = 200

    /// The question, e.g. "Run this command with 5 keys?".
    let title: String
    /// e.g. "claude ← zsh".
    let who: String
    /// The working directory, home shortened to "~".
    let folder: String
    /// The command, unshortened (see `ApprovalDetails.command`).
    let command: String
    /// What `items` are, e.g. "Keys it gets".
    let itemsTitle: String
    let items: [String]
    /// Files the command may run as a script, for "Show File" (see `scripts`). They may not exist.
    let scripts: [String]

    /// False when it is too much to show (and so too much to approve).
    var fits: Bool {
        command.count <= Self.commandLimit && items.count <= Self.itemLimit
            && command.split(separator: "\n", omittingEmptySubsequences: false).count <= Self.lineLimit
    }

    /// What the command says when a request doesn't fit. `names`: how many keys, fields or secrets it has.
    static func refusal(names: Int, importing: Bool = false) -> String {
        if names > itemLimit {
            return "refused: \(names) names are more than an approval shows (\(itemLimit)); "
                + (importing ? "split the file into smaller ones and import each with its own --title"
                             : "split it into several commands")
        }
        return "refused: the command is too long to read before approving it (more than \(commandLimit) characters "
            + "or \(lineLimit) lines); put it in a script"
    }

    /// `kind` is the request's (`ApprovalRecord.Kind`), `argv` the caller's arguments.
    static func make(kind: String, argv: [String], command: CommandText, exec: String?, cwd: String,
                     who: String, folder: String, items: [String]) -> ApprovalDetails {
        let count = items.count
        func many(_ one: String, _ other: String) -> String { count == 1 ? one : "\(count) \(other)" }
        let title: String, itemsTitle: String
        switch kind {
        case "run":
            title = "Run this command with \(many("this key", "keys"))?"
            itemsTitle = count == 1 ? "The key it gets" : "The keys it gets"
        case "inject":
            title = "Write \(many("this key", "keys")) to a file?"
            itemsTitle = "Written in plain text"
        case "get":
            title = "Print \(many("this key", "keys")) in plain text?"
            itemsTitle = "Printed"
        case "delete":
            title = "Permanently delete \(many("this secret", "secrets"))?"
            itemsTitle = "Deleted with its values, for good"
        default:
            title = "Store this new secret?"
            itemsTitle = "The new secret and its fields"
        }
        return ApprovalDetails(title: title, who: ApprovalText.flatten(who), folder: ApprovalText.flatten(folder),
                               command: kind == "run" ? runCommand(argv: argv, exec: exec) ?? command.full : command.full,
                               itemsTitle: itemsTitle, items: items.map(ApprovalText.flatten),
                               scripts: kind == "run" ? scripts(argv: argv, exec: exec, cwd: cwd) : [])
    }

    // MARK: The command

    /// A `run` command as it runs: the real program file, then each argument as the Touch ID text
    /// quotes it, except that a line break inside one also starts a new line here. The mark before it
    /// tells it from a line that is only wrapped.
    private static func runCommand(argv: [String], exec: String?) -> String? {
        guard let dash = ApprovalText.runSeparator(argv), dash + 1 < argv.count else { return nil }
        let words = [exec ?? argv[dash + 1]] + argv[(dash + 2)...]
        return words.map { ApprovalText.displayArgument($0, lineBreak: lineBreak + "\n") }.joined(separator: " ")
    }

    static let lineBreak = "\u{21B5}"

    // MARK: Show File

    private static let interpreters: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "fish", "node", "deno", "bun", "tsx",
                                                    "ts-node", "ruby", "perl", "php", "osascript", "python"]
    /// True for an option known to stand alone. After any other one, the next argument may be the option's
    /// value (`node --require ./x.js app.js`), so which argument is the script can't be told.
    private static func standsAlone(_ option: String, _ interpreter: String) -> Bool {
        if option.hasPrefix("--") { return option.contains("=") }
        let letters: String
        switch interpreter {
        case "sh", "bash", "zsh", "dash", "ksh": letters = "aefhilmnuvx"
        case "python": letters = "bBdEiIOPqsSuvx"
        case "deno": letters = "A"
        default: return false
        }
        return option.count > 1 && option.dropFirst().allSatisfy { letters.contains($0) }
    }

    /// The file a `run` command hands to an interpreter, or the program itself when it was named by
    /// its path (`./deploy.sh`). Absolute paths; whether one is there and is text is for the app to see.
    /// None when it isn't clear which file runs.
    static func scripts(argv: [String], exec: String?, cwd: String) -> [String] {
        guard let dash = ApprovalText.runSeparator(argv), dash + 1 < argv.count else { return [] }
        func absolute(_ path: String) -> String? {
            guard path.hasPrefix("/") || cwd.hasPrefix("/") else { return nil }
            return ((path.hasPrefix("/") ? path : cwd + "/" + path) as NSString).standardizingPath
        }
        let named = argv[dash + 1]
        let name = (named as NSString).lastPathComponent
        // python3.12 is python too.
        let base = name.hasPrefix("python") ? "python" : name
        guard interpreters.contains(base) else {
            return named.contains("/") ? [exec ?? absolute(named)].compactMap { $0 } : []
        }
        for (i, argument) in argv[(dash + 2)...].enumerated() {
            if i == 0, argument == "run", base == "bun" || base == "deno" { continue }
            if argument.hasPrefix("-") {
                let alone = standsAlone(argument, base)
                if !alone || argument.hasPrefix("--eval=") || argument.hasPrefix("--print=") { return [] }
                continue
            }
            return [absolute(argument)].compactMap { $0 }
        }
        return []
    }

    /// At most this much of a script is shown.
    static let scriptLimit = 256 * 1024

    /// The first `scriptLimit` bytes of a script, and one more when there is more. Nil when it can't be read
    /// or isn't a regular file: the opened file is what is checked, and a pipe put in its place doesn't block.
    static func readScript(_ path: String) -> Data? {
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        do { return try handle.read(upToCount: scriptLimit + 1) ?? Data() } catch { return nil }
    }

    /// A script's text, line by line, with characters that wouldn't show made visible. Nil when it
    /// isn't text.
    static func scriptLines(_ data: Data) -> [String]? {
        guard !data.contains(0) else { return nil }
        // A cut in the middle of a character isn't a reason to refuse the rest.
        guard let text = (0...3).lazy.compactMap({ String(data: data.dropLast($0), encoding: .utf8) }).first else { return nil }
        return text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { visible(String($0)) }
    }

    /// Characters the approval refuses in arguments, written out: `⟨U+202E⟩`.
    static func visible(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            if scalar != "\t", ApprovalText.isHidden(scalar) {
                out += "\u{27E8}U+" + String(format: "%04X", scalar.value) + "\u{27E9}"
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}

/// How Touch ID inside the approval window ended without a yes.
enum TouchIDEnd: Equatable {
    case notRecognised, lockedOut
    /// Something else took over for a moment (another app's dialog, the system).
    case interrupted
    /// The control doesn't work here; the system's dialog still does.
    case unusable

    init(_ error: Error?) {
        switch (error as? LAError)?.code {
        case .authenticationFailed?: self = .notRecognised
        case .biometryLockout?: self = .lockedOut
        case .systemCancel?, .appCancel?, .userCancel?: self = .interrupted
        default: self = .unusable
        }
    }

    var canRetry: Bool { self != .unusable }

    var note: String? {
        switch self {
        case .notRecognised: return "Touch ID didn\u{2019}t recognise that finger."
        case .lockedOut: return "Touch ID is locked after too many tries. Use your password."
        case .interrupted: return "Touch ID was interrupted."
        case .unusable: return nil
        }
    }
}
