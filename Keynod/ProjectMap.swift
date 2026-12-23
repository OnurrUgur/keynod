import CryptoKit
import Foundation

/// `keynod.toml`: which Keynod fields a project's commands get, by variable name.
/// It holds no values, so it can be committed with the project:
///
///     [env]
///     OPENAI_API_KEY = "OpenAI/Key"
///
///     [files]
///     ASC_KEY_PATH = "App Store Connect/Private Key"
///
/// `keynod run -- cmd` (no `--env` or `--file`) uses the nearest one, but only
/// after the user allowed that file's exact contents (`keynod allow`, see
/// `MapGrants`): a cloned repository could ship a mapping that asks for keys
/// it has no business with.
///
/// The parser reads a small, strict subset of TOML: comments, the `[env]` and
/// `[files]` tables, and `NAME = "<secret>/<field>"` with a basic or literal
/// string. Anything else is refused with its line number.
enum ProjectMap {
    static let fileName = "keynod.toml"
    /// A mapping is a short list of names; anything bigger is refused.
    static let maxSize = 64 * 1024

    struct Entry: Equatable {
        let name: String
        let ref: String
        /// From `[files]`: the value goes into a `0600` temp file whose path is the variable.
        let isFile: Bool
        let line: Int
    }

    struct Failure: Error, Equatable, CustomStringConvertible {
        /// Nil when the problem is the file as a whole.
        let line: Int?
        let reason: String

        var description: String { line.map { "line \($0): \(reason)" } ?? reason }
    }

    /// A name `keynod run` accepts: a letter or `_`, then letters, digits or `_`.
    static func isValidName(_ s: String) -> Bool {
        func letter(_ c: Unicode.Scalar) -> Bool { ("A"..."Z").contains(c) || ("a"..."z").contains(c) }
        guard let first = s.unicodeScalars.first, first == "_" || letter(first) else { return false }
        return s.unicodeScalars.allSatisfy { $0 == "_" || letter($0) || ("0"..."9").contains($0) }
    }

    /// Lowercase hex SHA-256 of the file's bytes: what an allowance is tied to.
    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func isDigest(_ text: String) -> Bool {
        text.count == 64 && text.unicodeScalars.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    /// The nearest mapping file: in `cwd`, then each parent folder. Inside the
    /// home folder the search stops there; elsewhere it goes up to `/`.
    static func find(from cwd: String, home: String, exists: (String) -> Bool) -> String? {
        var dir = URL(fileURLWithPath: cwd).standardized.path
        let insideHome = !home.isEmpty && home != "/" && (dir == home || dir.hasPrefix(home + "/"))
        while true {
            let candidate = dir == "/" ? "/" + fileName : dir + "/" + fileName
            if exists(candidate) { return candidate }
            if dir == "/" || (insideHome && dir == home) { return nil }
            dir = (dir as NSString).deletingLastPathComponent
            if dir.isEmpty { return nil }
        }
    }

    /// Every entry of a mapping file, in order.
    static func parse(_ input: String) throws -> [Entry] {
        var text = input
        if text.unicodeScalars.first == "\u{FEFF}" { text.unicodeScalars.removeFirst() }
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")

        var entries: [Entry] = []
        var table: String?
        var tablesSeen = Set<String>()
        var firstLine: [String: Int] = [:]
        for (index, raw) in text.components(separatedBy: "\n").enumerated() {
            let number = index + 1
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }

            if line.hasPrefix("[") {
                guard !line.hasPrefix("[["), let close = line.firstIndex(of: "]") else {
                    throw Failure(line: number, reason: "expected [env] or [files]")
                }
                let tableName = line[line.index(after: line.startIndex)..<close].trimmingCharacters(in: .whitespaces)
                try expectEnd(line[line.index(after: close)...], line: number)
                guard tableName == "env" || tableName == "files" else {
                    throw Failure(line: number, reason: "unknown table; \(fileName) has only [env] and [files]")
                }
                guard tablesSeen.insert(tableName).inserted else {
                    throw Failure(line: number, reason: "[\(tableName)] appears twice")
                }
                table = tableName
                continue
            }

            guard let equals = line.firstIndex(of: "=") else {
                throw Failure(line: number, reason: "expected NAME = \"<secret>/<field>\"")
            }
            guard let current = table else {
                throw Failure(line: number, reason: "put NAME = \"<secret>/<field>\" under [env] or [files]")
            }
            let name = line[..<equals].trimmingCharacters(in: .whitespaces)
            guard isValidName(name) else {
                throw Failure(line: number, reason: "the name before \"=\" is not a variable name "
                    + "(letters, digits and _, not starting with a digit)")
            }
            let ref = try string(line[line.index(after: equals)...], line: number)
            guard !ref.isEmpty, ref.contains("/"), !ref.hasPrefix("/"), !ref.hasSuffix("/") else {
                throw Failure(line: number, reason: "\(name) needs a reference like \"<secret>/<field>\"")
            }
            guard ref.unicodeScalars.allSatisfy({ $0 != "\n" && $0 != "\t" && !ApprovalText.isHidden($0) }) else {
                throw Failure(line: number, reason: "the reference for \(name) holds invisible or control characters")
            }
            if let earlier = firstLine[name] {
                throw Failure(line: number, reason: "\(name) is mapped twice (lines \(earlier) and \(number))")
            }
            firstLine[name] = number
            entries.append(Entry(name: name, ref: ref, isFile: current == "files", line: number))
        }
        guard !entries.isEmpty else {
            throw Failure(line: nil, reason: "maps nothing; add NAME = \"<secret>/<field>\" lines under [env] or [files]")
        }
        return entries
    }

    /// A basic ("...", with \" and \\) or literal ('...') string, then nothing but an optional comment.
    private static func string(_ rest: Substring, line: Int) throws -> String {
        let s = Array(rest.trimmingCharacters(in: .whitespaces).unicodeScalars)
        guard let quote = s.first, quote == "\"" || quote == "'" else {
            throw Failure(line: line, reason: "the reference must be in quotes")
        }
        var value = String.UnicodeScalarView()
        var i = 1
        var closed = false
        while i < s.count {
            let c = s[i]
            if c == quote {
                closed = true
                i += 1
                break
            }
            if quote == "\"", c == "\\" {
                guard i + 1 < s.count, s[i + 1] == "\"" || s[i + 1] == "\\" else {
                    throw Failure(line: line, reason: "only \\\" and \\\\ may be escaped in a reference")
                }
                value.append(s[i + 1])
                i += 2
                continue
            }
            value.append(c)
            i += 1
        }
        guard closed else { throw Failure(line: line, reason: "the quoted reference is never closed") }
        try expectEnd(Substring(String(String.UnicodeScalarView(s[i...]))), line: line)
        return String(value)
    }

    // MARK: Writing one

    /// `NAME = "<ref>"`, as `parse` reads it back.
    static func line(name: String, ref: String) -> String {
        let escaped = ref.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\(name) = \"\(escaped)\""
    }

    /// A new mapping file with `entries` under `[env]`, for `keynod import --map`. Nil when it wouldn't
    /// read back as exactly those entries (a title with invisible characters, or one that starts with "/").
    static func render(_ entries: [(name: String, ref: String)]) -> String? {
        let text = """
            # Which Keynod secret goes into which variable. No values: safe to commit.
            # Trust it with `keynod allow`, then use it with `keynod run -- <command>`.
            [env]

            """ + entries.map { line(name: $0.name, ref: $0.ref) + "\n" }.joined()
        guard let read = try? parse(text), read.map(\.name) == entries.map(\.name), read.map(\.ref) == entries.map(\.ref),
              Data(text.utf8).count <= maxSize else { return nil }
        return text
    }

    /// Only spaces and an optional `#` comment may follow.
    private static func expectEnd(_ rest: Substring, line: Int) throws {
        let tail = rest.trimmingCharacters(in: .whitespaces)
        guard tail.isEmpty || tail.hasPrefix("#") else { throw Failure(line: line, reason: "unexpected text after the value") }
    }
}

/// The mapping files the user allowed (`keynod allow`): each by its real path
/// and the SHA-256 of its exact bytes, so any change needs a new allowance.
/// The app keeps the list in `allowed-maps.json`, sealed with an HMAC under a key
/// derived from the vault seal key (`key(from:)`), so a list written by anything
/// but the app allows nothing.
enum MapGrants {
    struct Grant: Codable, Equatable {
        var path: String
        var digest: String
        /// The fields the user looked through in full when allowing the file (see `MapReview`); nil when
        /// the dialog itself named every reference, as a run then does again.
        var reviewed: [Reviewed]? = nil
    }

    /// A reference in the file and the field it named when the user looked through the list.
    struct Reviewed: Codable, Hashable {
        var ref: String
        var field: UUID
        var secret: String
        var label: String
    }

    private struct File: Codable {
        /// The encoded grants, exactly the bytes the seal covers.
        var list: Data
        var seal: Data
    }

    private static let label = Data("keynod.maps.v1|".utf8)

    /// The key that seals the list: derived from the vault seal key with HKDF-SHA256 and its
    /// own info string, so the vault seal key itself never authenticates anything but the vault.
    static func key(from sealKey: SymmetricKey) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: sealKey, info: Data("keynod.maps.v1".utf8), outputByteCount: 32)
    }

    static func seal(_ grants: [Grant], key: SymmetricKey) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let list = try? encoder.encode(grants) else { return nil }
        let mac = Data(HMAC<SHA256>.authenticationCode(for: label + list, using: key))
        return try? encoder.encode(File(list: list, seal: mac))
    }

    /// The grants in `file`, or nil when there is no key or the seal doesn't check.
    static func open(_ file: Data, key: SymmetricKey?) -> [Grant]? {
        guard let key, let sealed = try? JSONDecoder().decode(File.self, from: file),
              HMAC<SHA256>.isValidAuthenticationCode(sealed.seal, authenticating: label + sealed.list, using: key)
        else { return nil }
        return try? JSONDecoder().decode([Grant].self, from: sealed.list)
    }

    static func isAllowed(_ grants: [Grant], path: String, digest: String) -> Bool {
        grants.contains { $0.path == path && $0.digest == digest }
    }

    enum Allowance: Equatable {
        case itself
        /// The same contents are allowed at the same place in this folder, the main checkout of the
        /// git worktree the file is in.
        case mainCheckout(String)
    }

    /// `mainCheckout` finds a worktree's main checkout (`GitWorktree.main`). It is asked only when
    /// these exact contents were allowed somewhere, so other files are never looked at.
    static func allowance(_ grants: [Grant], path: String, digest: String,
                          mainCheckout: (String) -> GitWorktree.Main?) -> Allowance? {
        if isAllowed(grants, path: path, digest: digest) { return .itself }
        guard grants.contains(where: { $0.digest == digest }), let main = mainCheckout(path),
              isAllowed(grants, path: main.path, digest: digest) else { return nil }
        return .mainCheckout(main.folder)
    }

    /// True when these contents of the file are allowed and the user saw every one of `fields` in full
    /// when allowing them: the same reference, naming the same field under the same title and label.
    /// A secret added, renamed or replaced since then isn't covered.
    static func covers(_ grants: [Grant], path: String, digest: String, fields: [Reviewed]) -> Bool {
        guard let grant = grants.first(where: { $0.path == path && $0.digest == digest }),
              let reviewed = grant.reviewed else { return false }
        return Set(fields).isSubset(of: reviewed)
    }

    /// The file whose review covers `fields` for the mapping at `path`: itself, or the same file in the
    /// main checkout of the git worktree it is in (as in `allowance`). Nil when none does.
    static func covering(_ grants: [Grant], path: String, digest: String, fields: [Reviewed],
                         mainCheckout: (String) -> GitWorktree.Main?) -> String? {
        if covers(grants, path: path, digest: digest, fields: fields) { return path }
        guard grants.contains(where: { $0.digest == digest }), let main = mainCheckout(path),
              covers(grants, path: main.path, digest: digest, fields: fields) else { return nil }
        return main.path
    }

    /// One grant per path: allowing new contents replaces the old allowance.
    static func allowing(_ grants: [Grant], path: String, digest: String, reviewed: [Reviewed]? = nil) -> [Grant] {
        grants.filter { $0.path != path } + [Grant(path: path, digest: digest, reviewed: reviewed)]
    }

    static func removing(_ grants: [Grant], path: String) -> [Grant] {
        grants.filter { $0.path != path }
    }
}
