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
    /// before generic OpenAI `sk-`). Order breaks ties between equal spans and
    /// preserves detection priority between independent keys. A complete match
    /// takes precedence over a shorter match contained inside it.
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

    /// Whether `rules` can be used without stopping the app.
    static let rulesAreUsable = rulesURL.flatMap { try? loadRules(from: Data(contentsOf: $0)) } != nil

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

    struct TokenMatch {
        var range: NSRange
        let rule: Rule
        let priority: Int
    }

    /// Match against the unmodified text. Replacing one rule's match before
    /// looking for others can destroy a containing match and expose its remainder.
    private static func tokenMatches(in text: String) -> [TokenMatch] {
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        return rules.enumerated().flatMap { priority, rule in
            rule.regex.matches(in: text, range: all).compactMap { match in
                if rule.needsDigit && !ns.substring(with: match.range).contains(where: \.isNumber) { return nil }
                return TokenMatch(range: match.range, rule: rule, priority: priority)
            }
        }
    }

    /// Earlier starts first; for the same start prefer the whole, wider match.
    /// The original rule order breaks equal-span ties.
    static func positionOrdered(_ matches: [TokenMatch]) -> [TokenMatch] {
        matches.sorted {
            if $0.range.location != $1.range.location { return $0.range.location < $1.range.location }
            if $0.range.length != $1.range.length { return $0.range.length > $1.range.length }
            return $0.priority < $1.priority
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
        // Merge overlapping ranges in the original text, including partial
        // overlaps, so no character covered by either recognised shape survives.
        var spans: [TokenMatch] = []
        for match in positionOrdered(tokenMatches(in: out)) {
            if let last = spans.last, match.range.location < NSMaxRange(last.range) {
                spans[spans.count - 1].range = NSUnionRange(last.range, match.range)
            } else {
                spans.append(match)
            }
        }
        let result = NSMutableString(string: out)
        for span in spans.reversed() {
            result.replaceCharacters(in: span.range, with: marker(span.rule.kind))
        }
        return result as String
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
        let matches = tokenMatches(in: text)
        guard let first = matches.first else { return nil }
        let containing = matches.filter {
            $0.range.location <= first.range.location && NSMaxRange($0.range) >= NSMaxRange(first.range)
        }
        let whole = containing.max {
            if $0.range.length != $1.range.length { return $0.range.length < $1.range.length }
            return $0.priority > $1.priority
        } ?? first
        return Finding(kind: whole.rule.kind, label: whole.rule.label, value: ns.substring(with: whole.range))
    }
}
