import Darwin
import Foundation

/// `keynod scan`: finds keys that sit in files in plain text, with the Key Catcher rules.
/// Reads files on this Mac, changes nothing and sends nothing. A found value is compared
/// (to count each key once) and then dropped: a report has no place for one.
enum Scan {
    /// One key in a file: what it is and where, never its value.
    struct Hit: Equatable {
        let line: Int
        /// The Key Catcher kind ("OpenAI API Key"), or a `.env` variable's name.
        let kind: String
    }

    struct FileReport: Equatable {
        let path: String
        let hits: [Hit]
        /// Different keys among the hits.
        let keys: Int
    }

    // MARK: One file

    /// Characters that can be part of a key the rules know. Everything else ends a word.
    private static let wordBytes: [Bool] = {
        var table = [Bool](repeating: false, count: 256)
        for byte in "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-.:+=".utf8 { table[Int(byte)] = true }
        return table
    }()

    /// No rule matches anything shorter.
    static let shortestWord = 15

    /// The rules, each with text any match must contain (nil when that can't be told), so most
    /// files are done without running most patterns.
    private static let rules: [(rule: KeyCatcher.Rule, needs: [UInt8]?)] = KeyCatcher.rules.map {
        ($0, literalPrefix(of: $0.regex.pattern).map { Array($0.utf8) })
    }

    /// The plain characters a pattern starts with, after its leading lookbehind: "sk-ant-" for
    /// `(?<![A-Za-z0-9_-])sk-ant-[A-Za-z0-9_-]{20,}`. Nil when it starts with anything else.
    static func literalPrefix(of pattern: String) -> String? {
        var rest = Substring(pattern)
        if rest.hasPrefix("(?<!["), let close = rest.range(of: "])") { rest = rest[close.upperBound...] }
        var literal = ""
        while let c = rest.first {
            if c.isASCII, c.isLetter || c.isNumber || c == "_" || c == "-" {
                literal.append(c)
                rest = rest.dropFirst()
            } else if c == "\\", rest.dropFirst().first == "." {
                literal.append(".")
                rest = rest.dropFirst(2)
            } else {
                // A character before one of these may be absent, or there may be another choice.
                if c == "|" { return nil }
                if "?*{".contains(c) { literal = String(literal.dropLast()) }
                break
            }
        }
        return literal.count >= 2 ? literal : nil
    }

    /// Every key in a file's bytes. `isDotEnv` also reports `NAME=value` lines whose name says secret.
    static func scan(_ data: Data, isDotEnv: Bool = false) -> (hits: [Hit], keys: Int) {
        var found: [(line: Int, kind: String)] = []
        var values = Set<String>()

        // The long words of the file, one per line, with the line each came from: a small part of
        // most files, and all that the patterns (except a private key's header) can match in.
        var words: [UInt8] = []
        var starts: [Int] = []
        var lines: [Int] = []
        var pemLines: [Int] = []
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            wordBytes.withUnsafeBufferPointer { isWord in
                var i = 0
                var line = 1
                let count = bytes.count
                while i < count {
                    let byte = bytes[i]
                    if isWord[Int(byte)] {
                        let start = i
                        repeat { i += 1 } while i < count && isWord[Int(bytes[i])]
                        if i - start >= 10, isPrivateKeyHeader(bytes, at: i - 10) { pemLines.append(line) }
                        if i - start >= shortestWord {
                            starts.append(words.count)
                            lines.append(line)
                            words.append(contentsOf: bytes[start..<i])
                            words.append(0x0A)
                        }
                        continue
                    }
                    if byte == 0x0A { line += 1 }
                    // A line break written as \n (JSON, source code) isn't the first letter of a word.
                    if byte == 0x5C, i + 1 < count, [0x6E, 0x72, 0x74].contains(bytes[i + 1]) { i += 1 }
                    i += 1
                }
            }
        }

        for line in pemLines {
            found.append((line, "Private Key"))
            values.insert("private key at line \(line)")
        }
        if !words.isEmpty {
            let text = String(decoding: words, as: UTF8.self)
            let ns = text as NSString
            let all = NSRange(location: 0, length: ns.length)
            var covered = IndexSet()
            for (rule, needs) in rules {
                if let needs, !contains(words, needs) { continue }
                for match in rule.regex.matches(in: text, range: all) {
                    let range = match.range.location..<(match.range.location + match.range.length)
                    guard !covered.intersects(integersIn: range) else { continue }
                    let value = ns.substring(with: match.range)
                    if rule.needsDigit && !value.contains(where: \.isNumber) { continue }
                    if isPlaceholder(value) { continue }
                    covered.insert(integersIn: range)
                    values.insert(value)
                    found.append((lines[word(at: range.lowerBound, in: starts)], rule.kind))
                }
            }
        }
        if isDotEnv {
            let known = Set(found.map(\.line))
            for (line, name, value) in secretLines(String(decoding: data, as: UTF8.self)) where !known.contains(line) {
                found.append((line, name))
                values.insert(value)
            }
        }
        let hits = found.sorted { ($0.line, $0.kind) < ($1.line, $1.kind) }.map { Hit(line: $0.line, kind: $0.kind) }
        return (hits, values.count)
    }

    /// `-----BEGIN … PRIVATE KEY-----` at `start`, on one line. The word before the first space ends in "BEGIN".
    private static func isPrivateKeyHeader(_ bytes: UnsafeRawBufferPointer, at start: Int) -> Bool {
        guard bytes[start] == 0x2D, bytes[start + 9] == 0x4E else { return false }
        let end = min(start + 80, bytes.count)
        let text = String(decoding: bytes[start..<end], as: UTF8.self)
        guard text.hasPrefix("-----BEGIN "), let close = text.dropFirst(11).range(of: "-----") else { return false }
        let label = text[text.index(text.startIndex, offsetBy: 11)..<close.lowerBound]
        return (label.hasSuffix("PRIVATE KEY") || label.hasSuffix("PRIVATE KEY BLOCK"))
            && label.unicodeScalars.allSatisfy { $0 == " " || ("A"..."Z").contains($0) || ("0"..."9").contains($0) }
    }

    private static func contains(_ bytes: [UInt8], _ needle: [UInt8]) -> Bool {
        bytes.withUnsafeBytes { hay in
            needle.withUnsafeBytes { memmem(hay.baseAddress!, hay.count, $0.baseAddress!, $0.count) != nil }
        }
    }

    /// The word an offset is in: the last one that starts at or before it.
    private static func word(at offset: Int, in starts: [Int]) -> Int {
        var low = 0, high = starts.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if starts[middle] <= offset { low = middle } else { high = middle - 1 }
        }
        return low
    }

    /// "sk-ant-xxxxxxxxxxxxxxxxxxxxxxxx" in an example is not a key: its end has almost no variety.
    private static func isPlaceholder(_ value: String) -> Bool {
        Set(value.suffix(16)).count < 5
    }

    // MARK: .env files

    /// `.env`, `.env.local`, `prod.env`; not the examples people commit on purpose.
    static func isDotEnv(_ name: String) -> Bool {
        let name = name.lowercased()
        guard name == ".env" || name.hasPrefix(".env.") || name.hasSuffix(".env") else { return false }
        return !["example", "sample", "template", "dist", "defaults"].contains { name.hasSuffix("." + $0) || name.contains("." + $0 + ".") }
    }

    private static let secretWords: Set<String> = ["KEY", "APIKEY", "SECRET", "TOKEN", "PASSWORD", "PASSWD", "PASSPHRASE", "PASS", "PWD",
                                                   "CREDENTIAL", "CREDENTIALS", "PRIVATE"]
    private static let publicWords: Set<String> = ["PUBLIC", "PUBLISHABLE", "PUB"]

    /// Lines whose name says secret (`STRIPE_KEY`, not `NEXT_PUBLIC_KEY`) and whose value looks like
    /// one, and addresses with a password in them. The kind of the first is the variable's name.
    private static func secretLines(_ text: String) -> [(line: Int, name: String, value: String)] {
        var result: [(Int, String, String)] = []
        // "\r\n" is one Character, so splitting at "\n" alone would leave a Windows file as one line.
        let lines = text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
        for (index, raw) in lines.enumerated() {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("export ") { line = line.dropFirst(7).trimmingCharacters(in: .whitespaces) }
            guard !line.hasPrefix("#"), let equals = line.firstIndex(of: "=") else { continue }
            let name = line[..<equals].trimmingCharacters(in: .whitespaces)
            guard DotEnv.isValidName(name) else { continue }
            var value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if let quote = value.first, "\"'`".contains(quote), let close = value.dropFirst().firstIndex(of: quote) {
                value = String(value[value.index(after: value.startIndex)..<close])
            } else if let comment = value.range(of: " #") {
                value = value[..<comment.lowerBound].trimmingCharacters(in: .whitespaces)
            }
            let words = Set(name.uppercased().split(separator: "_").map(String.init))
            let named = !words.isDisjoint(with: secretWords) && words.isDisjoint(with: publicWords)
            if named && looksSecret(value) || hasPassword(value) { result.append((index + 1, name, value)) }
        }
        return result
    }

    private static func looksSecret(_ value: String) -> Bool {
        guard value.count >= 8, !value.contains(where: \.isWhitespace), !value.contains("://"),
              !["$", "<", "{", "/", "~", "./"].contains(where: value.hasPrefix), Set(value).count >= 5 else { return false }
        let lower = value.lowercased()
        return !["your", "changeme", "change-me", "change_me", "example", "placeholder", "replace", "todo", "dummy"].contains { lower.contains($0) }
    }

    /// `postgres://user:password@host`, except the ones every tutorial uses.
    private static func hasPassword(_ value: String) -> Bool {
        guard let scheme = value.range(of: "://"), let at = value[scheme.upperBound...].firstIndex(of: "@") else { return false }
        let login = value[scheme.upperBound..<at]
        guard !login.contains("/"), let colon = login.firstIndex(of: ":") else { return false }
        let password = String(login[login.index(after: colon)...]).lowercased()
        return !password.isEmpty && !password.hasPrefix("$") && !password.hasPrefix("<")
            && !["password", "postgres", "root", "admin", "secret", "test", "example", "mysql", "guest"].contains(password)
    }

    // MARK: Files and folders

    /// Folders with other people's code or build leftovers.
    static let skippedFolders: Set<String> = ["node_modules", ".git", ".hg", ".svn", ".build", "DerivedData", "Pods", ".venv", "venv",
                                              "__pycache__"]

    struct Skipped: Equatable {
        var binary = 0
        var large = 0
        var unreadable = 0
        var folders = Set<String>()
        /// More files than `maxFiles`: the rest wasn't looked at.
        var stopped = false
        /// Files and folders that are only in iCloud: reading one would download it.
        var cloud = 0

        /// Something that may hold a key wasn't looked at (binary files and `skippedFolders` are left out on purpose).
        var isIncomplete: Bool { large > 0 || unreadable > 0 || cloud > 0 || stopped }
    }

    static let maxFiles = 50_000
    static let maxSize = 10 * 1024 * 1024
    /// Transcripts are long, and each line is looked at once.
    static let maxTranscriptSize = 200 * 1024 * 1024

    private static func isOnlyInCloud(_ info: stat) -> Bool { info.st_flags & UInt32(SF_DATALESS) != 0 }

    /// The regular files under `path` (itself, when it is a file). Links aren't followed. A `path` that is
    /// neither a file nor a folder (a pipe, a device) can't be scanned and counts as unreadable.
    static func files(under path: String, skipped: inout Skipped, limit: Int = maxFiles) -> [String] {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            skipped.unreadable += 1
            return []
        }
        if (info.st_mode & S_IFMT) == S_IFREG { return [path] }
        guard (info.st_mode & S_IFMT) == S_IFDIR else {
            skipped.unreadable += 1
            return []
        }
        guard !isOnlyInCloud(info) else {
            skipped.cloud += 1
            return []
        }
        var files: [String] = []
        var folders = [path]
        while let folder = folders.popLast() {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else {
                skipped.unreadable += 1
                continue
            }
            for name in names.sorted() {
                let full = folder == "/" ? "/" + name : folder + "/" + name
                guard lstat(full, &info) == 0 else {
                    if errno != ENOENT { skipped.unreadable += 1 }
                    continue
                }
                switch info.st_mode & S_IFMT {
                case S_IFDIR:
                    if skippedFolders.contains(name) {
                        skipped.folders.insert(name)
                    } else if isOnlyInCloud(info) {
                        skipped.cloud += 1
                    } else {
                        folders.append(full)
                    }
                case S_IFREG:
                    guard files.count < limit else {
                        skipped.stopped = true
                        return files
                    }
                    files.append(full)
                default: break
                }
            }
        }
        return files
    }

    private enum Outcome { case report(FileReport), nothing, binary, large, unreadable, cloud }

    /// Held while a file over `maxSize` is read, so only one of those is in memory at a time.
    private static let largeFile = NSLock()

    private static func look(at path: String, maxSize limit: Int) -> Outcome {
        // Not through a link, and without waiting for a writer if the file became a pipe.
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return .unreadable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return .unreadable }
        guard !isOnlyInCloud(info) else { return .cloud }
        let size = Int(info.st_size)
        do {
            // The start is enough for most; a PDF, say, begins like text.
            var data = try handle.read(upToCount: 8192) ?? Data()
            if hasZero(data) { return .binary }
            guard size <= limit else { return .large }
            let alone = size > Scan.maxSize
            if alone { largeFile.lock() }
            defer { if alone { largeFile.unlock() } }
            // Only up to the size it had: a log may be growing.
            if size > data.count { data.append(try handle.read(upToCount: size - data.count) ?? Data()) }
            if hasZero(data) { return .binary }
            let (hits, keys) = scan(data, isDotEnv: isDotEnv((path as NSString).lastPathComponent))
            return hits.isEmpty ? .nothing : .report(FileReport(path: path, hits: hits, keys: keys))
        } catch {
            return .unreadable
        }
    }

    /// Scans files side by side; the reports come in the files' order, only for files with a key.
    /// A binary file is unreadable, not just left out, when it was asked for by name (`named`).
    static func reports(_ files: [String], maxSize: Int = maxSize, named: Set<String> = [], skipped: inout Skipped) -> [FileReport] {
        var outcomes = [Outcome](repeating: .nothing, count: files.count)
        _ = rules // Loaded once, before the threads start.
        outcomes.withUnsafeMutableBufferPointer { slots in
            let base = UncheckedSlots(slots.baseAddress)
            DispatchQueue.concurrentPerform(iterations: files.count) { i in
                let outcome = autoreleasepool { look(at: files[i], maxSize: maxSize) }
                base.pointer?[i] = outcome
            }
        }
        var reports: [FileReport] = []
        for (path, outcome) in zip(files, outcomes) {
            switch outcome {
            case .report(let report): reports.append(report)
            case .nothing: break
            case .binary: if named.contains(path) { skipped.unreadable += 1 } else { skipped.binary += 1 }
            case .large: skipped.large += 1
            case .unreadable: skipped.unreadable += 1
            case .cloud: skipped.cloud += 1
            }
        }
        return reports
    }

    private static func hasZero(_ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in bytes.baseAddress.map { memchr($0, 0, bytes.count) != nil } ?? false }
    }

    /// Each iteration writes its own slot, so sharing the pointer is safe.
    private struct UncheckedSlots<T>: @unchecked Sendable {
        let pointer: UnsafeMutablePointer<T>?
        init(_ pointer: UnsafeMutablePointer<T>?) { self.pointer = pointer }
    }

    // MARK: Where to look

    enum Place {
        case project, profile, history, agent, transcripts
    }

    /// Outside the project: files in the home folder that keys tend to end up in. Nothing in
    /// Desktop, Documents or Downloads, so macOS doesn't ask on the terminal's behalf.
    static let homePlaces: [(Place, [String])] = [
        (.profile, [".zshrc", ".zprofile", ".zshenv", ".zlogin", ".bashrc", ".bash_profile", ".profile", ".config/fish/config.fish"]),
        (.history, [".zsh_history", ".bash_history", ".local/share/fish/fish_history"]),
        (.agent, [".claude.json", ".claude/settings.json", ".claude/settings.local.json", ".codex/config.toml", ".cursor/mcp.json",
                  ".gemini/settings.json", ".copilot/mcp-config.json", ".codeium/windsurf/mcp_config.json",
                  "Library/Application Support/Claude/claude_desktop_config.json",
                  "Library/Application Support/Code/User/mcp.json", "Library/Application Support/Code/User/settings.json"]),
        (.transcripts, [".claude/projects"]),
    ]

    /// True for the home folder and every folder above it: walking one would go through Desktop and Documents.
    static func holdsHome(_ folder: String, home: String) -> Bool {
        folder == home || folder == "/" || home.hasPrefix(folder + "/")
    }

    /// Which kind of place a file is, for the advice under the list.
    static func place(of path: String, home: String) -> Place {
        for (place, paths) in homePlaces where paths.contains(where: { path == home + "/" + $0 || path.hasPrefix(home + "/" + $0 + "/") }) {
            return place
        }
        return path.contains("/.claude/settings") ? .agent : .project
    }

    // MARK: The report

    struct Result {
        var reports: [FileReport]
        /// Transcripts are one line in the text: how many files were looked at and the ones with a key.
        var transcripts: (files: Int, reports: [FileReport]) = (0, [])
        var files: Int
        var skipped: Skipped

        var isClean: Bool { reports.isEmpty && transcripts.reports.isEmpty }
        /// 1 when a key was found, 2 when none was but something wasn't looked at, 0 when it is clean.
        var exitStatus: Int32 { !isClean ? 1 : skipped.isIncomplete ? 2 : 0 }
    }

    /// A path as it may be printed: a file can be named after the key it holds.
    private static func printable(_ path: String) -> String { KeyCatcher.redact(ApprovalText.sanitize(path)) }

    static func text(_ result: Result, home: String) -> String {
        func shown(_ path: String) -> String { printable(ApprovalText.tilde(path, home: home)) }
        func keys(_ n: Int) -> String { "\(n) key\(n == 1 ? "" : "s")" }
        func files(_ n: Int) -> String { "\(n) file\(n == 1 ? "" : "s")" }

        var rows = result.reports.map { report -> (String, String, String) in
            let listed = report.hits.prefix(4).map { "\($0.kind) (line \($0.line))" }.joined(separator: ", ")
            let more = report.hits.count - 4
            return (shown(report.path), keys(report.keys), listed + (more > 0 ? ", +\(more) more" : ""))
        }
        let transcripts = result.transcripts
        if !transcripts.reports.isEmpty {
            rows.append(("~/.claude/projects (transcripts)", keys(transcripts.reports.reduce(0) { $0 + $1.keys }),
                         "in \(transcripts.reports.count) of \(files(transcripts.files)); `keynod scan ~/.claude/projects` names them"))
        }
        let width = min(rows.map(\.0.count).max() ?? 0, 60)
        var lines = rows.map { row in
            row.0.padding(toLength: max(width, row.0.count), withPad: " ", startingAt: 0) + "  "
                + row.1.padding(toLength: max(8, row.1.count), withPad: " ", startingAt: 0) + "  " + row.2
        }
        if !lines.isEmpty { lines.append("") }

        let total = (result.reports + transcripts.reports).reduce(0) { $0 + $1.keys }
        let clean = result.skipped.isIncomplete ? "No keys found in what could be read" : "No keys found in \(files(result.files))"
        lines.append(result.isClean ? "\(clean). Nothing was changed or sent anywhere."
            : "\(keys(total)) in \(rows.count) place\(rows.count == 1 ? "" : "s"). Nothing was changed or sent anywhere.")
        var left: [String] = []
        if result.skipped.binary > 0 { left.append("\(result.skipped.binary) binary") }
        if result.skipped.large > 0 { left.append("\(result.skipped.large) very large") }
        if result.skipped.unreadable > 0 { left.append("\(result.skipped.unreadable) unreadable") }
        if !left.isEmpty || !result.skipped.folders.isEmpty {
            lines.append("Skipped: " + (left.isEmpty ? [] : [left.joined(separator: ", ") + " files"])
                .appending(contentsOf: result.skipped.folders.sorted()).joined(separator: ", "))
        }
        if result.skipped.stopped { lines.append("Stopped after \(maxFiles) files; scan smaller folders to see the rest.") }
        if result.skipped.cloud > 0 { lines.append("Left out, only in iCloud (reading would download it): \(result.skipped.cloud).") }
        if result.skipped.isIncomplete { lines.append("This scan is incomplete: a key may be in what wasn't looked at.") }

        let advice = advice(result, home: home)
        if !advice.isEmpty { lines.append(contentsOf: [""] + advice) }
        return lines.joined(separator: "\n")
    }

    private static func advice(_ result: Result, home: String) -> [String] {
        var lines: [String] = []
        let env = result.reports.filter { isDotEnv(($0.path as NSString).lastPathComponent) }
        // A command is printed only for a path that shows as it is: a folder's name could draw on the terminal.
        let plain = env.filter { printable($0.path) == $0.path }
        for report in plain.prefix(3) {
            lines.append("Move the .env:  keynod import \(ClaudeHooks.shellQuoted(report.path))")
        }
        if plain.isEmpty, !env.isEmpty { lines.append("Move the .env with `keynod import`.") }
        let others = result.reports.filter { report in !env.contains(report) }.map { place(of: $0.path, home: home) }
        if others.contains(.profile) {
            lines.append("In a shell profile:  store the key with `keynod secret add`, hand it over with `keynod run --env`, delete the line.")
        }
        if others.contains(.agent) || others.contains(.history) || others.contains(.transcripts) || !result.transcripts.reports.isEmpty {
            lines.append("In agent settings, a shell history or a transcript:  make a new key at the provider, then delete the old one there.")
        }
        if others.contains(.project) {
            lines.append("In another file:  if it was ever committed, make a new key. The old one stays in the history.")
        }
        return lines
    }

    /// For scripts: every hit with its file and line, and what was skipped.
    static func json(_ result: Result) -> String {
        let hits = (result.reports + result.transcripts.reports).flatMap { report in
            report.hits.map { ["file": KeyCatcher.redact(report.path), "line": $0.line, "kind": $0.kind] as [String: Any] }
        }
        let object: [String: Any] = [
            "found": hits, "files": result.files, "incomplete": result.skipped.isIncomplete,
            "skipped": ["binary": result.skipped.binary, "large": result.skipped.large, "unreadable": result.skipped.unreadable,
                        "folders": result.skipped.folders.sorted(), "stopped": result.skipped.stopped,
                        "cloud": result.skipped.cloud] as [String: Any],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

private extension Array {
    func appending(contentsOf other: [Element]) -> [Element] { self + other }
}
