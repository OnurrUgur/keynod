import Foundation

/// Reads the `NAME=value` lines of a dotenv file for `keynod import`.
///
/// Understands what common loaders write: blank lines, `#` comments, an
/// optional `export`, single, double and backtick quotes (values may span
/// lines, as PEM keys do), `\n`, `\r`, `\t`, `\"` and `\\` inside double
/// quotes, and an inline comment after a space. Where loaders disagree in a way
/// that could silently cut a secret, it stops instead: an unclosed quote, text
/// after a closing quote, or a line that isn't `NAME=value`.
///
/// Errors and notes name lines and variable names only. A value never appears
/// in either, so nothing printed by `keynod import` can leak one.
enum DotEnv {
    struct Entry: Equatable {
        let name: String
        let value: String
        /// The line the variable starts on (1-based).
        let line: Int
        /// In single quotes or backticks: taken exactly as written.
        let literal: Bool
        /// In any quotes: a `#` inside is part of the value for every loader.
        var quoted = false
        /// Unquoted and starting with `#` right after `=` (`KEY=#abc`): read as a comment, so
        /// the value is empty, though `#abc` may have been meant as the value.
        var startsWithHash = false
    }

    struct Failure: Error, Equatable, CustomStringConvertible {
        /// Nil when the problem is the file as a whole.
        let line: Int?
        let reason: String

        var description: String { line.map { "line \($0): \(reason)" } ?? reason }
    }

    /// What `keynod import` stores, after duplicates and empty values are sorted out.
    struct Plan: Equatable {
        var variables: [Entry]
        /// Things the user should know (never a value).
        var notes: [String]
        /// Variables with text in the file that isn't stored: `KEY=#abc`, or an earlier, different value.
        var leftOut: [String] = []
    }

    /// The most variables one import stores.
    static let maxVariables = 100

    /// A name `keynod run --env` accepts: a letter or `_`, then letters, digits or `_`.
    static func isValidName(_ s: String) -> Bool {
        guard let first = s.unicodeScalars.first, first == "_" || isLetter(first) else { return false }
        return s.unicodeScalars.allSatisfy { $0 == "_" || isLetter($0) || ("0"..."9").contains($0) }
    }

    private static func isLetter(_ s: Unicode.Scalar) -> Bool {
        ("A"..."Z").contains(s) || ("a"..."z").contains(s)
    }

    private static func isBlank(_ s: Unicode.Scalar) -> Bool { s == " " || s == "\t" }

    /// Every `NAME=value` in `input`, in order (duplicates included).
    static func parse(_ input: String) throws -> [Entry] {
        var text = input
        if text.unicodeScalars.first == "\u{FEFF}" { text.unicodeScalars.removeFirst() }
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let s = Array(text.unicodeScalars)
        var entries: [Entry] = []
        var i = 0
        var line = 1

        func skipToLineEnd() {
            while i < s.count, s[i] != "\n" { i += 1 }
        }

        while i < s.count {
            while i < s.count, isBlank(s[i]) { i += 1 }
            guard i < s.count else { break }
            if s[i] == "\n" {
                i += 1
                line += 1
                continue
            }
            if s[i] == "#" {
                skipToLineEnd()
                continue
            }

            let start = line
            let nameStart = i
            while i < s.count, s[i] != "=", s[i] != "\n" { i += 1 }
            guard i < s.count, s[i] == "=" else { throw Failure(line: start, reason: "expected NAME=value") }
            var name = String(String.UnicodeScalarView(s[nameStart..<i])).trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("export ") || name.hasPrefix("export\t") {
                name = String(name.dropFirst("export".count)).trimmingCharacters(in: .whitespaces)
            }
            // The text before "=" is not repeated: on a malformed line it could be part of a key.
            guard isValidName(name) else {
                throw Failure(line: start, reason: "the name before \"=\" is not a variable name "
                    + "(letters, digits and _, not starting with a digit)")
            }
            i += 1
            let valueStart = i
            while i < s.count, isBlank(s[i]) { i += 1 }
            let hashRightAfterEquals = i == valueStart && i < s.count && s[i] == "#"

            var value = String.UnicodeScalarView()
            var literal = false
            var quoted = false
            if i < s.count, s[i] == "\"" || s[i] == "'" || s[i] == "`" {
                let quote = s[i]
                literal = quote != "\""
                quoted = true
                i += 1
                var closed = false
                while i < s.count {
                    let c = s[i]
                    if c == quote {
                        closed = true
                        i += 1
                        break
                    }
                    if quote == "\"", c == "\\", i + 1 < s.count {
                        let next = s[i + 1]
                        switch next {
                        case "n": value.append("\n")
                        case "r": value.append("\r")
                        case "t": value.append("\t")
                        case "\"": value.append("\"")
                        case "\\": value.append("\\")
                        default:
                            value.append(c)
                            value.append(next)
                            if next == "\n" { line += 1 }
                        }
                        i += 2
                        continue
                    }
                    if c == "\n" { line += 1 }
                    value.append(c)
                    i += 1
                }
                guard closed else { throw Failure(line: start, reason: "a quoted value is never closed") }
                while i < s.count, isBlank(s[i]) { i += 1 }
                if i < s.count, s[i] != "\n" {
                    guard s[i] == "#" else {
                        throw Failure(line: line, reason: "unexpected text after the closing quote")
                    }
                    skipToLineEnd()
                }
            } else {
                // Unquoted: up to the end of the line, or to a "#" that follows a space or tab.
                while i < s.count, s[i] != "\n" {
                    if s[i] == "#", value.isEmpty || value.last.map(isBlank) == true { break }
                    value.append(s[i])
                    i += 1
                }
                skipToLineEnd()
                while let last = value.last, isBlank(last) { value.removeLast() }
            }
            entries.append(Entry(name: name, value: String(value), line: start, literal: literal,
                                 quoted: quoted, startsWithHash: hashRightAfterEquals))
        }
        return entries
    }

    /// What one import stores: each name once (the last value wins), empty
    /// values left out, in the order the names first appear.
    static func plan(_ entries: [Entry], limit: Int = DotEnv.maxVariables) throws -> Plan {
        var order: [String] = []
        var latest: [String: Entry] = [:]
        var lines: [String: [Int]] = [:]
        var passedOver = Set<String>()
        for entry in entries {
            let earlier = latest[entry.name]
            if earlier == nil { order.append(entry.name) }
            if entry.startsWithHash { passedOver.insert(entry.name) }
            if let earlier, !earlier.value.isEmpty, earlier.value != entry.value { passedOver.insert(entry.name) }
            latest[entry.name] = entry
            lines[entry.name, default: []].append(entry.line)
        }

        var notes: [String] = []
        var variables: [Entry] = []
        var byFolded: [String: String] = [:]
        for name in order {
            guard let entry = latest[name] else { continue }
            let seen = lines[name] ?? []
            if seen.count > 1 {
                let list = seen.map { String($0) }.joined(separator: ", ")
                notes.append("\(name) is set on lines \(list); the last value is imported")
            }
            if entry.value.isEmpty {
                notes.append(entry.startsWithHash
                    ? "\(name) was skipped: an unquoted value that starts with # is read as a comment; "
                        + "put it in quotes if the # is part of the value"
                    : "\(name) is empty and was skipped")
                continue
            }
            // Keynod matches field labels without case, so these two couldn't be told apart.
            if let other = byFolded[name.lowercased()] {
                throw Failure(line: entry.line, reason: "\(other) and \(name) differ only in case; "
                    + "Keynod matches field names without case, so rename one of them")
            }
            byFolded[name.lowercased()] = name
            if !entry.literal, entry.value.contains("${") {
                notes.append("\(name) refers to another variable (${...}); it is stored as written, not expanded")
            }
            if !entry.quoted, entry.value.contains("#") {
                notes.append("\(name) has a # in its unquoted value; it was kept as part of the value "
                    + "(some loaders cut the value there)")
            }
            variables.append(entry)
        }
        guard !variables.isEmpty else { throw Failure(line: nil, reason: "no variable with a value to import") }
        guard variables.count <= limit else {
            throw Failure(line: nil, reason: "\(variables.count) variables is more than one import takes (\(limit)); "
                + "split the file")
        }
        return Plan(variables: variables, notes: notes, leftOut: order.filter(passedOver.contains))
    }

    /// Values that are still a reference to another tool's secret store, not the secret itself:
    /// 1Password's `op://...`, also inside the `{{ }}` that `op inject` needs when it holds a space.
    static func unresolvedReferences(in variables: [Entry]) -> [Entry] {
        variables.filter { variable in
            guard variable.value.hasPrefix("{{") else { return variable.value.hasPrefix("op://") }
            return variable.value.dropFirst(2).drop(while: \.isWhitespace).hasPrefix("op://")
        }
    }

    // MARK: Settings and secrets

    /// Words that mark a variable as a secret, whatever its value looks like.
    private static let secretWords: Set<String> = [
        "KEY", "KEYS", "APIKEY", "SECRET", "SECRETS", "TOKEN", "TOKENS", "PASSWORD", "PASSWD", "PASS", "PASSPHRASE", "PWD", "PW", "CODE",
        "PRIVATE", "CREDENTIAL", "CREDENTIALS", "CREDS", "AUTH", "DSN", "SALT", "PIN", "OTP", "SEED", "MNEMONIC", "SIGNATURE",
        "SIGNING", "CERT", "WEBHOOK", "COOKIE", "SESSION", "LICENSE",
    ]
    /// Build tools put these variables into code that browsers download, so they are public already.
    private static let publicPrefixes = ["NEXT_PUBLIC_", "NUXT_PUBLIC_", "EXPO_PUBLIC_", "GATSBY_", "PUBLIC_", "REACT_APP_", "VITE_"]
    private static let settingValues: Set<String> = [
        "true", "false", "yes", "no", "on", "off", "development", "production", "test", "testing", "staging", "local",
        "debug", "info", "warn", "warning", "error", "trace", "verbose", "silent", "localhost", "127.0.0.1", "0.0.0.0", "::1",
    ]

    /// True for a variable that looks like a setting (`PORT=3000`, `NODE_ENV=development`) rather than a
    /// secret. Only ever a suggestion for `--plain`: nothing is stored readable because of it. When in doubt, no.
    static func looksLikeSetting(_ entry: Entry) -> Bool {
        let name = entry.name.uppercased()
        guard Set(name.split(separator: "_").map(String.init)).isDisjoint(with: secretWords),
              !secretWords.contains(where: { ($0.count >= 5 || $0 == "PASS" || $0 == "PWD") && name.contains($0) }) else { return false }
        // An address with a login in it (`postgres://app:...@db`).
        if let scheme = entry.value.range(of: "://"), entry.value[scheme.upperBound...].contains("@") { return false }
        if publicPrefixes.contains(where: name.hasPrefix) { return true }
        let value = entry.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return settingValues.contains(value) || (value.count <= 5 && !value.isEmpty && value.allSatisfy { ("0"..."9").contains($0) })
    }

    // MARK: Checking a file against the Vault

    /// What `keynod import --check` found out about a file's variables. Names only: no value is compared.
    struct Check: Equatable {
        /// In the project's mapping, and the reference there names a field in the Vault.
        var ready: [String] = []
        /// In the Vault under this name, but the mapping doesn't have it: the reference to add.
        var unmapped: [(name: String, ref: String)] = []
        /// In the mapping, but its reference names nothing in the Vault.
        var broken: [(name: String, ref: String)] = []
        /// Neither.
        var missing: [String] = []
        /// Mapped under `[files]`: a command gets the path of a file, not the value the `.env` gives it.
        var asFile: [String] = []
        /// Text in the file that an import doesn't store (`Plan.leftOut`).
        var leftOut: [String] = []

        /// Every variable is mapped to a field that exists, and nothing in the file was passed over.
        var isComplete: Bool { unmapped.isEmpty && broken.isEmpty && missing.isEmpty && asFile.isEmpty && leftOut.isEmpty }

        static func == (a: Check, b: Check) -> Bool {
            a.ready == b.ready && a.missing == b.missing && a.asFile == b.asFile && a.leftOut == b.leftOut
                && a.unmapped.elementsEqual(b.unmapped, by: ==)
                && a.broken.elementsEqual(b.broken, by: ==)
        }
    }

    /// `mapping` is the project's mapping by variable; `inVault` says whether a reference names a field;
    /// `stored` is the reference of a field the Vault has under that variable's name; `files` are the
    /// variables mapped under `[files]`.
    static func check(_ names: [String], mapping: [String: String], files: Set<String> = [], leftOut: [String] = [],
                      inVault: (String) -> Bool, stored: (String) -> String?) -> Check {
        var check = Check(leftOut: leftOut)
        for name in names {
            if let ref = mapping[name] {
                if !inVault(ref) {
                    check.broken.append((name, ref))
                } else if files.contains(name) {
                    check.asFile.append(name)
                } else {
                    check.ready.append(name)
                }
            } else if let ref = stored(name) {
                check.unmapped.append((name, ref))
            } else {
                check.missing.append(name)
            }
        }
        return check
    }

    // MARK: Title

    /// The title `keynod import` gives a file by default: its folder and its name, e.g. "my-app .env".
    static func defaultTitle(for path: String) -> String {
        let name = (path as NSString).lastPathComponent
        let folder = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        return folder.isEmpty || folder == "/" ? name : "\(folder) \(name)"
    }
}
