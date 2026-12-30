import Foundation

/// The Mac ↔ iPhone approval link. The Mac app, the iPhone app, and the unit
/// tests all compile this folder.
///
/// The Mac writes a signed request to the user's private CloudKit database and
/// the iPhone answers with a signed decision. Secret values never travel: an
/// approval only carries per-field keys, sealed to a one-time key that lives in
/// the waiting Mac process.
enum Link {
    /// CloudKit container identifier read from Info.plist (`KeynodCloudContainer`).
    /// Empty or unset disables iCloud gracefully so local-only Mac builds work without a Team ID.
    static var containerID: String? {
        let raw = Bundle.main.object(forInfoDictionaryKey: "KeynodCloudContainer") as? String
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty, !trimmed.contains("$(") else { return nil }
        return trimmed
    }

    /// The zone both apps can always find: every pairing starts here, and a pairing made before Macs
    /// had zones of their own stays here.
    static let zoneName = "keynod"
    /// The zone of one Mac's requests, remote mode, stay-awake state and phone commands, named by
    /// its signing key, so no two Macs share records.
    static func zoneName(forMac macKey: Data) -> String {
        "keynod-" + LinkCrypto.sha256(macKey).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
    static let version = 1
    /// The version of a request its notification can't show whole: it is approved only from the card in the
    /// app. iPhone builds that approve any request from its notification refuse this version altogether.
    static let cardVersion = 2
    /// The most text (command and summary) a notification that can approve a request may hold.
    static let notificationLimit = 600
    /// How long the iPhone can answer a secret approval request.
    static let requestTTL: TimeInterval = 10 * 60
    /// Questions (a reply to Claude, a decision, a code) may wait longer.
    static let questionTTL: TimeInterval = 60 * 60
    static let questionKinds: Set<String> = ["permission", "reply", "decide", "code"]
    /// The longest a request of this kind may stay open; the phone refuses longer ones.
    static func maxLifetime(kind: String) -> TimeInterval {
        questionKinds.contains(kind) ? questionTTL : requestTTL
    }
    /// How long a command from the phone stays valid.
    static let commandTTL: TimeInterval = 10 * 60
    /// How long one that starts or changes a stay-awake session does: two minutes, and the clocks may differ.
    /// A Mac that was asleep must not start one that nobody expects any more.
    static let awakeSetTTL: TimeInterval = 2 * 60 + clockSkew
    /// How often the Mac repeats its stay-awake state during a session, and when the iPhone stops relying on it.
    static let awakeRepeat: TimeInterval = 5 * 60
    static let awakeStale: TimeInterval = 12 * 60
    /// When the iPhone says that the Mac hasn't answered. The Mac looks every 10 seconds.
    static let answerWait: TimeInterval = 45
    /// How long a pairing code stays valid.
    static let pairingTTL: TimeInterval = 10 * 60
    /// How often a waiting side looks at iCloud.
    static let pollInterval: TimeInterval = 2
    /// Clock difference tolerated between the Mac and the iPhone.
    static let clockSkew: TimeInterval = 2 * 60
    /// Text in the pairing QR code starts with this.
    static let pairingPrefix = "keynod-pair:"

    enum RecordType {
        static let request = "KeynodRequest"
        static let response = "KeynodResponse"
        static let pairing = "KeynodPairing"
        static let pairingAck = "KeynodPairingAck"
        static let mode = "KeynodMode"
        static let command = "KeynodCommand"
        static let awake = "KeynodAwake"
    }

    /// CloudKit field names.
    enum Field {
        /// The exact bytes that were signed (JSON).
        static let payload = "payload"
        /// Raw P-256 ECDSA signature over `payload`.
        static let signature = "sig"
        /// HMAC over `payload` (pairing replies only).
        static let mac = "mac"
        /// Push text of a request. Unsigned copies of the signed payload; the
        /// iPhone app shows the signed version once it has checked it.
        static let title = "title"
        static let subtitle = "subtitle"
        static let body = "body"
        static let expires = "expires"
        /// A question's pictures (CKAsset JPEGs), "img0"..."img3". Each is bound to the
        /// signed payload by its SHA-256 (`LinkRequest.imageHashes`).
        static func image(_ n: Int) -> String { "img\(n)" }
    }

    /// At most this many pictures travel with one question.
    static let maxImages = 4

    static func requestName(_ id: UUID) -> String { "req-" + id.uuidString }
    static func responseName(_ id: UUID) -> String { "resp-" + id.uuidString }
    static func pairingName(_ id: UUID) -> String { "pair-" + id.uuidString }
    static func pairingAckName(_ id: UUID) -> String { "pairack-" + id.uuidString }
    /// The one remote-mode record; whoever changes the mode overwrites it.
    static let modeName = "mode"
    /// The one stay-awake record; the Mac overwrites it whenever its state changes.
    static let awakeName = "awake"
    static func commandName(_ id: UUID) -> String { "cmd-" + id.uuidString }

    /// Request id from a record name, nil for other records.
    static func requestID(fromName name: String) -> UUID? {
        name.hasPrefix("req-") ? UUID(uuidString: String(name.dropFirst(4))) : nil
    }
}

// MARK: - Messages

/// One approval request, as the Mac signs it.
struct LinkRequest: Codable, Equatable {
    /// A concealed field the approval releases.
    struct Item: Codable, Equatable {
        var field: UUID
        /// Secret title and field label, for display.
        var secret: String
        var label: String
        /// Public half of the field's protection key (x963). The phone derives
        /// the field key from it with its own field key (Face ID).
        var eph: Data
    }

    var v = Link.version
    var id: UUID
    var macName: String
    var created: Date
    var expires: Date
    /// "run", "inject", "get", "create", "delete", "allow", "permission", "reply", "decide" or "code".
    var kind: String
    /// Who asked, e.g. "claude ← zsh".
    var who: String
    /// e.g. "keynod run -- fastlane beta".
    var command: String
    /// Working directory, home shortened to "~".
    var cwd: String
    /// What the approval opens, e.g. "App Store Connect: Private Key, Issuer ID".
    var summary: String
    /// Empty for create, delete, allow, and questions, which release no keys.
    var items: [Item]
    /// One-time key agreement public key (x963). Field keys in the answer are
    /// sealed to it; its private half exists only in the waiting Mac process.
    var reply: Data
    /// Questions only: the text to read on the phone, e.g. Claude's last message.
    var body: String? = nil
    /// "decide" / "reply": the answers the phone offers as buttons.
    var options: [String]? = nil
    /// "text" when the phone may answer in its own words, "code" for a one-time code.
    var input: String? = nil
    /// Questions only: lowercase hex SHA-256 of each attached picture (JPEG), in order.
    var imageHashes: [String]? = nil
    /// Questions only: the agent whose hook asks, e.g. "Codex". Nil means Claude Code, also from a
    /// Mac whose Keynod is older. It is what the hook says about itself; `who` is what the Mac
    /// read from the kernel.
    var agent: String? = nil

    /// The agent a question's texts name.
    var agentName: String { agent ?? "Claude" }

    /// Questions wait for an answer in words or a choice; approvals open secrets.
    var isQuestion: Bool { Link.questionKinds.contains(kind) }

    /// The notification left something out, so its Approve only opens the card (see `Link.cardVersion`).
    var isCardOnly: Bool { v == Link.cardVersion }

    /// The calling process, with the agent's name in front when it doesn't say so itself.
    var pushTitle: String {
        guard let agent, !who.lowercased().hasPrefix(agent.lowercased()) else { return who }
        return "\(agent) \u{00B7} \(who)"
    }
    /// Names the Mac too: with several, "Approve" on the notification must say which one asks.
    var pushSubtitle: String { "\(macName) \u{00B7} \(cwd)" }
    var pushBody: String { "\(command) \u{00B7} \(summary)" }
}

/// A remote command from the iPhone to the Mac ("lock", "sleep", "awake-on", "awake-off", "awake-set").
/// Signed by the phone; the Mac runs each once, in the order of `at`, and only while it is fresh.
struct LinkCommand: Codable, Equatable {
    var v = Link.version
    var id: UUID
    var action: String
    var at: Date
    /// For `awake-set`: when the session ends, and whether it may use the battery. A Mac that doesn't know the
    /// action runs nothing. (`awake-on` with these would start another session than the one asked for.)
    var until: Date? = nil
    var battery: Bool? = nil

    /// The time to give a command. The Mac runs only newer ones than its last, so an iPhone's clock that was set
    /// back a little must not hold them up. After more than that, the Mac refuses the last one's time anyway.
    static func time(after last: Date?, now: Date = Date()) -> Date {
        guard let last, last >= now, last.timeIntervalSince(now) < Link.clockSkew - 5 else { return now }
        return last.addingTimeInterval(0.001)
    }

    /// Why the Mac doesn't run it, as a `LinkAnswer` result. Nil while its time is right.
    ///
    /// `changedHere`: when someone at the Mac itself last started, changed or ended a session. A command that took
    /// longer must not undo that.
    func refusal(changedHere: Date? = nil, now: Date = Date()) -> String? {
        if at >= now.addingTimeInterval(Link.clockSkew) { return LinkAnswer.badTime }
        if isAboutSleep, let changedHere, changedHere <= now, at < changedHere { return LinkAnswer.overtaken }
        let startsSession = action == "awake-set" || action == "awake-on"
        return now.timeIntervalSince(at) < (startsSession ? Link.awakeSetTTL : Link.commandTTL) ? nil : LinkAnswer.late
    }

    /// Each of these takes the place of the one before it.
    private var isAboutSleep: Bool { action != "lock" }

    /// What to do with the commands in iCloud: the ones to run now, oldest first, and the answers to the others.
    ///
    /// `newest`: when the last one that ran was given. Only newer ones run, so a copy saved to iCloud again, or one
    /// that arrives after a newer one, does nothing. `answered` ones had their answer.
    static func sort(_ commands: [LinkCommand], after newest: Date?, answered: Set<UUID> = [], changedHere: Date? = nil,
                     now: Date = Date()) -> (run: [LinkCommand], refused: [LinkAnswer]) {
        // Saved while this Mac's clock was far ahead: it would block every command from now on.
        let newest = newest.map { $0 < now.addingTimeInterval(Link.clockSkew) ? $0 : .distantPast } ?? .distantPast
        var seen = answered, run: [LinkCommand] = [], refused: [LinkAnswer] = []
        for command in commands.sorted(by: { ($0.at, $0.id.uuidString) < ($1.at, $1.id.uuidString) }) {
            // With the same time, it is the newest itself: it ran.
            guard command.at != newest, seen.insert(command.id).inserted else { continue }
            guard let result = command.at < newest ? LinkAnswer.late : command.refusal(changedHere: changedHere, now: now) else {
                run.append(command)
                continue
            }
            refused.append(LinkAnswer(id: command.id, result: result))
            // Someone changed their mind, and only the first wish is still in time. Neither is what they want.
            if command.isAboutSleep {
                refused += run.filter(\.isAboutSleep).map { LinkAnswer(id: $0.id, result: LinkAnswer.late) }
                run.removeAll(where: \.isAboutSleep)
            }
        }
        return (run, refused)
    }
}

/// What came of one command. A result this version doesn't know is a problem without a name.
struct LinkAnswer: Codable, Equatable {
    var id: UUID
    var result: String

    static let done = "done"
    static let unplugged = "unplugged"
    static let powerUnknown = "power-unknown"
    static let batteryLow = "battery-low"
    static let hot = "hot"
    /// The end is too far away, or the command comes from the future.
    static let badTime = "bad-time"
    /// The command arrived too long after it was given, or after a newer one.
    static let late = "late"
    /// Someone at the Mac itself started, changed or ended a session after the command was given.
    static let overtaken = "overtaken"
    /// The last session is still ending.
    static let notOver = "not-over"
    static let failed = "failed"
}

/// A command that the iPhone sent and the Mac hasn't answered.
struct LinkAsked: Equatable {
    let id: UUID
    let action: String
    let at: Date

    /// What to say while there is no answer. The Mac looks every ten seconds, unless it is asleep or offline.
    enum Wait { case waiting, noAnswer, never }

    func wait(now: Date = Date()) -> Wait {
        let time = now.timeIntervalSince(at)
        return time < Link.answerWait ? .waiting : time < Self.expires ? .noAnswer : .never
    }

    /// By then the Mac wouldn't run it any more, whatever the clocks say.
    private static let expires = Link.commandTTL + Link.clockSkew

    /// The Mac reported something after that, so there is nothing left to wait for.
    func isOver(by state: LinkAwake) -> Bool { state.at.timeIntervalSince(at) > Self.expires }

    /// What is left after the Mac's `answers`, oldest first, and what the card has to say now: a problem, or
    /// `.some(nil)` to take back the last one. Nil when the answers change nothing there.
    static func settle(_ asked: [LinkAsked], with answers: [LinkAnswer]) -> (left: [LinkAsked], problem: String??) {
        var settled = 0, problem: String??
        for (index, one) in asked.enumerated() {
            guard let answer = answers.last(where: { $0.id == one.id }) else { continue }
            // The Mac runs them in order, so an older one without an answer won't get any.
            settled = index + 1
            if let text = answer.problem(with: one.action) {
                problem = .some(text)
            } else if one.action.hasPrefix("awake") {
                // Whatever went wrong before, this one worked. A lock says nothing about that.
                problem = .some(nil)
            }
        }
        return (Array(asked.dropFirst(settled)), problem)
    }
}

/// The iPhone's answer to one request.
struct LinkResponse: Codable, Equatable {
    /// `answer` replies to a question with a choice or text.
    enum Decision: String, Codable { case approve, deny, answer }

    /// One field key, sealed to the request's one-time key.
    struct Key: Codable, Equatable {
        var field: UUID
        var eph: Data
        var box: Data
    }

    var v = Link.version
    var request: UUID
    /// SHA-256 of the exact request payload the phone checked.
    var requestHash: Data
    var decision: Decision
    var at: Date
    /// Approvals only: one per request item.
    var keys: [Key]
    /// Answers only: the option picked.
    var choice: String? = nil
    /// Answers only: free text or a code, sealed to the request's one-time key
    /// (it may be a secret, and iCloud must not read it).
    var text: LinkCrypto.Protected? = nil
}

/// What the pairing QR code carries (Mac → iPhone, shown on screen).
struct PairOffer: Codable, Equatable {
    var v = Link.version
    var id: UUID
    var macName: String
    /// The Mac's signing public key (x963).
    var macKey: Data
    /// Proves that the reply comes from the device that scanned the code.
    var secret: Data
    var expires: Date
    /// This Mac can use a zone of its own (`Link.zoneName(forMac:)`); absent from older Macs.
    var ownZone: Bool? = nil

    var qrText: String { Link.pairingPrefix + LinkCoding.base64URL((try? LinkCoding.encode(self)) ?? Data()) }

    init(id: UUID = UUID(), macName: String, macKey: Data, secret: Data, expires: Date, ownZone: Bool? = true) {
        self.ownZone = ownZone
        self.id = id
        self.macName = macName
        self.macKey = macKey
        self.secret = secret
        self.expires = expires
    }

    /// Parses the QR text (spaces and line breaks are ignored).
    init(qrText: String) throws {
        let text = qrText.filter { !$0.isWhitespace }
        guard text.hasPrefix(Link.pairingPrefix),
              let data = LinkCoding.fromBase64URL(String(text.dropFirst(Link.pairingPrefix.count))) else {
            throw LinkError.malformed("not a Keynod pairing code")
        }
        self = try LinkCoding.decode(PairOffer.self, from: data)
        guard v == Link.version else { throw LinkError.wrongVersion }
        guard secret.count == 32, macKey.count == 65 else { throw LinkError.malformed("pairing code is damaged") }
    }
}

/// The iPhone's public keys, sent back through iCloud after the scan.
struct PairReply: Codable, Equatable {
    var v = Link.version
    var pairing: UUID
    var phoneName: String
    /// Signs approvals. Secure Enclave, Face ID.
    var approveKey: Data
    /// Derives field keys. Secure Enclave, Face ID.
    var fieldKey: Data
    /// Signs denials. Secure Enclave, no Face ID (quick reject from a notification).
    var denyKey: Data
    /// The iPhone took the offer of a zone of the Mac's own; absent from older iPhones, which keep
    /// to `Link.zoneName`.
    var ownZone: Bool? = nil
}

/// The Mac's final word on a pairing, signed with its key from the QR code.
struct PairAck: Codable, Equatable {
    var v = Link.version
    var pairing: UUID
    var accepted: Bool
    /// SHA-256 of the reply payload the Mac accepted. The phone takes an
    /// acceptance only if it matches its own reply, so the Mac can't silently
    /// have paired with a different (swapped) reply that shows the same code.
    var reply: Data?
}

/// What the Mac keeps about its paired iPhone.
struct PairedPhone: Codable, Equatable {
    var name: String
    var approveKey: Data
    var fieldKey: Data
    var denyKey: Data
    var pairedAt: Date
    /// Both sides agreed on a zone of this Mac's own.
    var ownZone: Bool? = nil

    init(reply: PairReply, pairedAt: Date = Date()) {
        ownZone = reply.ownZone
        name = reply.phoneName
        approveKey = reply.approveKey
        fieldKey = reply.fieldKey
        denyKey = reply.denyKey
        self.pairedAt = pairedAt
    }
}

/// Remote mode: on, the Mac sends requests only to the iPhone; off, only Touch ID
/// on the Mac asks. Either device may change it; the newest signed change wins.
struct LinkMode: Codable, Equatable {
    var v = Link.version
    var remote: Bool
    var at: Date
    /// "mac" or "phone", for display.
    var by: String
}

/// Whether the Mac is being kept awake, as the Mac reports it to the
/// iPhone. Signed by the Mac only; the phone shows it and trusts it for nothing else.
///
/// `v` stays the same for new fields: a phone compares it exactly, and ignores fields it doesn't know.
struct LinkAwake: Codable, Equatable {
    var v = Link.version
    /// When the Mac may sleep again; nil while stay-awake is off.
    var until: Date?
    /// When the Mac wrote this.
    var at: Date
    /// The end of a session that lasts only while the lid is open. Not in `until`, where an older iPhone
    /// would show it as one that goes on with the lid closed.
    var lidOpenUntil: Date? = nil
    /// The session may use the battery.
    var battery: Bool? = nil
    /// Normal sleep couldn't be turned back on.
    var stuck: Bool? = nil
    /// The Mac's time zone, to show its time when it isn't the iPhone's.
    var zone: String? = nil
    /// What came of the last commands, newest last. Nil from a Mac that doesn't answer (Keynod 0.6.0 and older).
    var answers: [LinkAnswer]? = nil

    /// The Mac knows `awake-set` and answers.
    var answersCommands: Bool { answers != nil }

    /// The session's end, whatever the lid; nil when there is none or that time has passed.
    func sessionEnd(now: Date = Date()) -> Date? {
        guard let end = until ?? lidOpenUntil, end > now else { return nil }
        return end
    }

    /// Something the iPhone would go on showing if this Mac were gone, so the Mac repeats it.
    func isRepeated(now: Date = Date()) -> Bool { stuck == true || sessionEnd(now: now) != nil }

    /// The Mac stopped repeating its state, so it may be asleep, off or offline. Or its clock is off, and nobody can tell.
    func isStale(now: Date = Date()) -> Bool {
        answersCommands && isRepeated(now: now) && (now.timeIntervalSince(at) > Link.awakeStale || isFromTheFuture(now: now))
    }

    func isFromTheFuture(now: Date = Date()) -> Bool { at > now.addingTimeInterval(Link.clockSkew) }

    /// Whether this one takes the place of `current`. The newest wins, except over one from a clock that was ahead.
    func replaces(_ current: LinkAwake?, now: Date = Date()) -> Bool {
        guard let current else { return true }
        return self != current && (at > current.at || current.isFromTheFuture(now: now))
    }

    /// Whether this one, after `last`, shows that the last problem is gone: a session is there, or sleep is back on.
    func isBetter(than last: LinkAwake?, now: Date = Date()) -> Bool {
        guard stuck != true, let last else { return false }
        return last.stuck == true || last.sessionEnd(now: now) == nil && sessionEnd(now: now) != nil
    }

    /// The time the Mac stays awake until; nil when it is off or that time has passed.
    func activeUntil(now: Date = Date()) -> Date? {
        guard let until, until > now else { return nil }
        return until
    }
}

/// What the iPhone keeps about one paired Mac.
struct PairedMac: Codable, Equatable, Identifiable {
    /// What the iPhone calls it, set at pairing (`PairedMacs.name`).
    var name: String
    var macKey: Data
    var pairedAt: Date
    /// Both sides agreed on a zone of this Mac's own.
    var ownZone: Bool? = nil
    /// Names the iPhone's keys for this Mac; nil for a pairing made when an iPhone had one Mac.
    var slot: String? = nil

    /// The key is the Mac: a new name doesn't make it another one, nor the same name the same one.
    var id: Data { macKey }
    var zoneName: String { ownZone == true ? Link.zoneName(forMac: macKey) : Link.zoneName }
}

// MARK: - Encoding

enum LinkCoding {
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return try encoder.encode(value)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw LinkError.malformed("unreadable \(type)")
        }
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func fromBase64URL(_ text: String) -> Data? {
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        return Data(base64Encoded: s)
    }
}

enum LinkError: Error, Equatable, CustomStringConvertible {
    case badSignature
    case expired
    case wrongRequest
    case wrongVersion
    case badKey
    case missingKeys
    case denied
    /// The request names pictures that weren't handed over (fetch them and check again).
    case missingImages
    case malformed(String)

    var description: String {
        switch self {
        case .badSignature: "the signature doesn't match the paired device"
        case .expired: "the request has expired"
        case .wrongRequest: "the answer belongs to another request"
        case .wrongVersion: "the other device runs an incompatible Keynod version"
        case .badKey: "a key could not be read"
        case .missingKeys: "the answer doesn't cover exactly the requested fields"
        case .denied: "denied on iPhone"
        case .missingImages: "the request's pictures are missing"
        case .malformed(let what): what
        }
    }
}

// MARK: - Cleanup

/// Which leftover records to delete. Requests and pairings normally delete
/// their records when they close; these are the ones an interrupted run (quit,
/// crash, shutdown mid-request) left behind.
enum LinkCleanup {
    struct Item {
        var name: String
        /// A request's signed-for expiry (its `expires` field).
        var expires: Date?
        /// When iCloud first stored the record.
        var created: Date?
    }

    /// Slack for clock differences and for answers that are still being picked up.
    static let grace: TimeInterval = 60

    /// Names of records to delete. Never the mode record; never a request that
    /// can still be answered (a waiting request is unexpired by definition) or
    /// an answer to one.
    ///
    /// `pairingOnly`: in the zone where pairings start, a Mac with a zone of its own leaves
    /// everything else to the Mac that uses it.
    static func stale(_ items: [Item], pairingOnly: Bool = false, now: Date = Date()) -> [String] {
        func requestIsOver(_ item: Item) -> Bool {
            guard let end = item.expires ?? item.created.map({ $0.addingTimeInterval(Link.requestTTL) }) else { return false }
            return end.addingTimeInterval(grace) < now
        }
        let requests = Dictionary(items.filter { $0.name.hasPrefix("req-") }.map { ($0.name, $0) },
                                  uniquingKeysWith: { first, _ in first })
        return items.compactMap { item in
            let name = item.name
            if pairingOnly, !name.hasPrefix("pair-"), !name.hasPrefix("pairack-") { return nil }
            if name.hasPrefix("req-") {
                return requestIsOver(item) ? name : nil
            }
            if name.hasPrefix("resp-") {
                if let request = requests["req-" + name.dropFirst(5)], !requestIsOver(request) { return nil }
                guard let created = item.created else { return name }
                return created.addingTimeInterval(grace) < now ? name : nil
            }
            if name.hasPrefix("cmd-") {
                guard let created = item.created else { return nil }
                return created.addingTimeInterval(Link.commandTTL + grace) < now ? name : nil
            }
            if name.hasPrefix("pair-") || name.hasPrefix("pairack-") {
                guard let created = item.created else { return nil }
                return created.addingTimeInterval(Link.pairingTTL + grace) < now ? name : nil
            }
            return nil
        }
    }
}
