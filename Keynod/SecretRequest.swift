import Foundation

/// A key an agent asks for because it isn't in the Vault yet (`keynod secret request`, or
/// `request_secret` in `keynod mcp`). The user types it into Keynod's own window, or declines;
/// whoever asked is told only how that ended (`Outcome`), never anything about the value.
struct SecretRequest: Equatable {
    struct Problem: Error, Equatable, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    enum Outcome: String {
        case stored, declined, timedOut
        /// The asker went away first, so nobody is told.
        case withdrawn
    }

    static let defaultField = "Key"
    static let reasonLimit = 200
    /// How long the window waits. Under the 10 minutes Claude Code gives a command at most, so the
    /// agent hears "timed out" instead of having its command stopped.
    static let timeout: TimeInterval = 9 * 60

    let title: String
    let field: String
    /// The asker's own words, on one line; nil when it gave none.
    let reason: String?

    var reference: String { "\(title)/\(field)" }

    /// Checked before a window opens. The names must be short enough for a later approval to name
    /// the secret in full, and hold nothing invisible.
    init(title: String?, field: String?, reason: String?) throws {
        let title = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let field = (field ?? Self.defaultField).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw Problem("missing title: name the service the key is for, e.g. \"Resend\"") }
        guard !field.isEmpty else { throw Problem("empty field name") }
        for name in [title, field] {
            guard ApprovalText.pathDisplaysFaithfully(name), ApprovalText.flatten(name) == name else {
                throw Problem("a title or field name can't hold line breaks, repeated spaces or invisible characters")
            }
            guard !name.contains("/") else { throw Problem("a title or field name can't contain \"/\"") }
            // The window quotes these names: one with a quote in it could go on in Keynod's voice.
            guard !name.contains(where: Self.isQuote) else { throw Problem("a title or field name can't contain double quotes") }
        }
        guard ApprovalText.fieldsFit(["\(title)/\(field)"]) else {
            throw Problem("the title and field name are too long: together at most \(ApprovalText.fieldNameLimit - 1) characters")
        }
        let reason = String(ApprovalText.flatten(reason ?? "").map { Self.isQuote($0) ? "'" : $0 })
        guard reason.count <= Self.reasonLimit else {
            throw Problem("the reason is too long: at most \(Self.reasonLimit) characters")
        }
        self.title = title
        self.field = field
        self.reason = reason.isEmpty ? nil : reason
    }

    private static func isQuote(_ c: Character) -> Bool { "\"\u{201C}\u{201D}\u{201E}\u{201F}\u{2033}\u{FF02}".contains(c) }

    /// All that the asker hears.
    func answer(_ outcome: Outcome) -> String {
        switch outcome {
        case .stored: return "stored \"\(reference)\""
        case .declined, .withdrawn: return "declined"
        case .timedOut: return "timed out"
        }
    }

    static func alreadyExists(_ title: String) -> String {
        "a secret titled \"\(title)\" already exists; a request never changes one (use its reference, or another title)"
    }

    // MARK: The window's words

    var headline: String { "Add \u{201C}\(title)\u{201D} to your Vault?" }

    static func askedBy(_ who: String, folder: String) -> String {
        "Asked by \(who)" + (folder.isEmpty ? "" : " in \(folder)")
    }

    static let reasonLabel = "Its reason, in its own words (Keynod can\u{2019}t check it)"
    static let noReason = "It gave no reason."
    static let promise = "It learns only whether you added the key, never the key itself. Keynod asks you again before a command uses it."
    static let warning = "Didn\u{2019}t expect this? Decline it. Never type your Mac password or a bank login here: Keynod doesn\u{2019}t need them."

    // MARK: What the user typed

    /// The value to store: without the spaces and line breaks around it that copying often adds.
    static func value(typed: String) throws -> Data {
        let value = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw Problem("Type or paste the key first.") }
        if value.hasPrefix("-----BEGIN"), !value.contains(where: \.isNewline) {
            throw Problem("This key file lost its line breaks when it was pasted. Decline, then add the file itself in Keynod.")
        }
        return Data(value.utf8)
    }
}

/// How often requests may put a window in front of the user: one at a time, and none for a while
/// after several in a row ended without a key.
struct SecretRequestLimit {
    static let refusals = 3
    static let pause: TimeInterval = 10 * 60

    private var isOpen = false
    /// Requests in a row that ended without a key, and when the last one did.
    private var refused = 0
    private var lastRefused = Date.distantPast

    /// Why no window may open now, or nil: then it counts as open until `close`.
    mutating func open(at now: Date) -> String? {
        if isOpen { return "refused: another request for a key is waiting on the user's Mac; wait for its answer" }
        if refused >= Self.refusals {
            // A clock set back ends the pause instead of stretching it.
            if (0..<Self.pause).contains(now.timeIntervalSince(lastRefused)) {
                return "refused: the last \(Self.refusals) requests for a key ended without one; talk to the user "
                    + "before you ask again (possible \(Int(Self.pause / 60)) minutes after the last of them)"
            }
            refused = 0
        }
        isOpen = true
        return nil
    }

    /// `nil`: it ended in an error.
    mutating func close(_ outcome: SecretRequest.Outcome?, at now: Date) {
        isOpen = false
        if outcome == .stored {
            refused = 0
        } else {
            refused += 1
            lastRefused = now
        }
    }
}
