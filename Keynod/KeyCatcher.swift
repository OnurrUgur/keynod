import Foundation

/// Spots API keys, tokens, and private keys in copied text so they can be
/// saved straight into the Vault or cleared from the clipboard.
/// Rules inspect shape only; nothing leaves the Mac and values are never logged.
/// Provider shapes live in `KeyCatcherRules.json` (see CONTRIBUTING, "Add a provider");
/// PEM private keys are matched here, from header to footer.
enum KeyCatcher {
    /// A secret found in copied text. Prints as its kind only so values can never leak to logs.
    struct Finding: Equatable, CustomStringConvertible, CustomDebugStringConvertible {
        /// e.g. "OpenAI API Key"; also the default title of the secret created from it.
        let kind: String
        /// The label of the concealed field in that secret.
        let label: String
        let value: String

        var description: String { kind }
        var debugDescription: String { kind }
    }

    /// One shape from `KeyCatcherRules.json`, the bundled list of providers.
    struct Rule {
        let kind: String
        let label: String
        let regex: NSRegularExpression
        /// Dashed words ("sk-this-is-just-a-long-slug") look like keys; real ones carry digits.
        let needsDigit: Bool
    }

    struct RulesError: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    /// `KeyCatcherRules.json`, read only from the bundle this code is in: the signed
    /// app (the test bundle in unit tests), never from the data folder or the environment.
    /// Run as the `keynod` command (a symlink outside the app, e.g. `keynod mcp`), this
    /// code's bundle is not the app, so the file comes from the `Keynod.app` that holds
    /// the real executable (symlinks resolved): still the signed app, never a path the
    /// caller chooses.
    static var rulesURL: URL? {
        let own = Bundle(for: BundleToken.self)
        // Through the symlink, `own` is the symlink's folder (a bare executable's "bundle"), where
        // anyone could drop a file: it is used only when it really is the app or the test bundle.
        if ["app", "xctest"].contains(own.bundleURL.pathExtension) {
            return own.url(forResource: "KeyCatcherRules", withExtension: "json")
        }
        return AppIdentity.appBundleURL().flatMap { Bundle(url: $0) }?
            .url(forResource: "KeyCatcherRules", withExtension: "json")
    }

    private final class BundleToken {}

    /// The rules in file order: most specific first (e.g. `sk-ant-` and `sk-or-v1-`
    /// before generic OpenAI `sk-`), since the first rule that matches names the key.
    /// A missing or broken file stops the app, like a bad built-in pattern would:
    /// redaction must never quietly fall back to recognising nothing.
    static let rules: [Rule] = {
        do {
            guard let url = rulesURL else { throw RulesError("KeyCatcherRules.json is not in the app bundle") }
            return try loadRules(from: Data(contentsOf: url))
        } catch {
            fatalError("Keynod: Key Catcher rules can't be loaded (\(error)); reinstall Keynod")
        }
    }()

    private static let ruleKeys: Set<String> = ["kind", "label", "pattern", "needsDigit"]

    /// Parses the rules file strictly: `{"rules": [{"kind", "label", "pattern", "needsDigit"?}, ...]}`.
    /// An unknown key (a typo such as `needDigit`), an empty name, a pattern that doesn't
    /// compile or that matches empty text is an error naming the rule, so a bad entry
    /// fails the tests instead of silently changing what is recognised.
    static func loadRules(from data: Data) throws -> [Rule] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw RulesError("the file isn't a JSON object")
        }
        guard Set(root.keys) == ["rules"], let list = root["rules"] as? [Any], !list.isEmpty else {
            throw RulesError("the file must hold only a non-empty \"rules\" list")
        }
        return try list.enumerated().map { (index, item) throws -> Rule in
            let at = "rule \(index + 1)"
            guard let entry = item as? [String: Any] else { throw RulesError("\(at) isn't an object") }
            if let unknown = Set(entry.keys).subtracting(ruleKeys).sorted().first {
                throw RulesError("\(at) has an unknown key \"\(unknown)\"")
            }
            func text(_ key: String) throws -> String {
                guard let value = entry[key] as? String,
                      !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw RulesError("\(at) needs a non-empty \"\(key)\"")
                }
                return value
            }
            let kind = try text("kind")
            let label = try text("label")
            let pattern = try text("pattern")
            var needsDigit = false
            if let flag = entry["needsDigit"] {
                guard let number = flag as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
                    throw RulesError("\(at) (\(kind)): \"needsDigit\" must be true or false")
                }
                needsDigit = number.boolValue
            }
            let regex: NSRegularExpression
            do { regex = try NSRegularExpression(pattern: pattern) } catch {
                throw RulesError("\(at) (\(kind)): the pattern doesn't compile")
            }
            if regex.firstMatch(in: "", range: NSRange(location: 0, length: 0)) != nil {
                throw RulesError("\(at) (\(kind)): the pattern matches empty text")
            }
            return Rule(kind: kind, label: label, regex: regex, needsDigit: needsDigit)
        }
    }

    private static let pemBegin = try! NSRegularExpression(pattern: "-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY(?: BLOCK)?-----")
    private static let pemEnd = try! NSRegularExpression(pattern: "-----END (?:[A-Z0-9]+ )*PRIVATE KEY(?: BLOCK)?-----")

    /// `text` with every secret the rules recognise replaced by a short marker
    /// such as "‹redacted OpenAI API Key›". A private key goes from its header
    /// to its footer (to the end of the text if the footer is missing). Best
    /// effort: a secret without a known shape is left as it is.
    static func redact(_ text: String) -> String {
        var out = text
        func marker(_ kind: String) -> String { "\u{2039}redacted \(kind)\u{203A}" }

        while let begin = pemBegin.firstMatch(in: out, range: NSRange(location: 0, length: (out as NSString).length)) {
            let ns = out as NSString
            let rest = NSRange(location: begin.range.location, length: ns.length - begin.range.location)
            let upper = pemEnd.firstMatch(in: out, range: rest).map { NSMaxRange($0.range) } ?? ns.length
            out = ns.replacingCharacters(in: NSRange(location: begin.range.location, length: upper - begin.range.location),
                                         with: marker("Private Key"))
        }
        for rule in rules {
            let ns = out as NSString
            let matches = rule.regex.matches(in: out, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            let result = NSMutableString(string: ns)
            for match in matches.reversed() {
                if rule.needsDigit && !ns.substring(with: match.range).contains(where: \.isNumber) { continue }
                result.replaceCharacters(in: match.range, with: marker(rule.kind))
            }
            out = result as String
        }
        return out
    }

    /// The first secret found in `text`, or nil.
    static func detect(_ text: String) -> Finding? {
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)

        // A private key is saved whole, from its header to its footer.
        if let begin = pemBegin.firstMatch(in: text, range: all) {
            let rest = NSRange(location: begin.range.location, length: ns.length - begin.range.location)
            let upper = pemEnd.firstMatch(in: text, range: rest).map { NSMaxRange($0.range) } ?? ns.length
            let block = ns.substring(with: NSRange(location: begin.range.location, length: upper - begin.range.location))
            return Finding(kind: "Private Key", label: "Private Key", value: block.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        for rule in rules {
            for match in rule.regex.matches(in: text, range: all) {
                let token = ns.substring(with: match.range)
                if rule.needsDigit && !token.contains(where: \.isNumber) { continue }
                return Finding(kind: rule.kind, label: rule.label, value: token)
            }
        }
        return nil
    }
}
