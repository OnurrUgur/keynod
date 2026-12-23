import Foundation
import LocalAuthentication

/// One request the `keynod` command asked the user to approve, and how it ended.
/// It holds names only: never a value, the command's arguments, its environment or its output.
struct ApprovalRecord: Codable, Equatable, Identifiable {
    enum Kind: String, Codable {
        case run, inject, get, create, `import`, delete, allow, request
    }

    enum Decision: String, Codable {
        /// Touch ID on this Mac, or Face ID on the paired iPhone.
        case approved
        case denied
        /// The command stopped (a timeout, Ctrl-C) while the dialog was up.
        case withdrawn
        /// The iPhone request, or the window for a requested key, ran out of time.
        case expired
        /// The dialog ended another way (the system cancelled it, Touch ID unavailable, an error).
        case failed
    }

    enum Device: String, Codable { case mac, iPhone }

    var id: UUID
    var date: Date
    var kind: Kind
    var decision: Decision
    /// Where it was answered; nil when nobody answered.
    var device: Device?
    /// Who asked, as the approval named it; nil when that can't be told reliably (shown as Unknown).
    var caller: String?
    /// Handled as an agent's request: Claude Code or `keynod mcp` among the caller's parent
    /// processes, or a parent chain that couldn't be followed to launchd (`CallerInfo.fromAgent`).
    var agent: Bool
    /// The caller's working directory, home shortened to "~".
    var folder: String?
    /// What it named: "Secret/Field" for run, inject, get and request, the new secret for create and
    /// import, titles for delete, references for allow.
    var items: [String]
    /// It ran under a repeat approval: nobody was asked this time.
    var repeated: Bool? = nil
    /// One line more about it, e.g. why a repeat was asked again.
    var detail: String? = nil
}

extension ApprovalRecord.Decision {
    /// A dialog that approved nothing: Cancel (or a failed Touch ID) and a no on the iPhone are
    /// denials; `withdrawn` is a command that stopped while the dialog was up.
    init(failure: Error, withdrawn: Bool) {
        if withdrawn {
            self = .withdrawn
        } else if let e = failure as? LinkError {
            self = e == .denied ? .denied : (e == .expired ? .expired : .failed)
        } else if let e = failure as? LAError, e.code == .userCancel || e.code == .authenticationFailed {
            self = .denied
        } else {
            self = .failed
        }
    }
}

/// What a request will be recorded as, decided before its dialog opens; the outcome is added after.
struct ApprovalNote {
    static let itemLimit = 20
    static let itemLength = 120
    static let callerLength = 80
    static let folderLength = 200
    static let detailLength = 160

    let kind: ApprovalRecord.Kind
    let caller: String?
    let agent: Bool
    let folder: String?
    let items: [String]
    var detail: String?

    /// Everything is flattened to one line (no control, invisible or bidi characters) and shortened.
    init(kind: ApprovalRecord.Kind, caller: String?, agent: Bool, folder: String?, items: [String]) {
        self.kind = kind
        self.caller = caller.map { Self.clean($0, Self.callerLength) }.flatMap { $0.isEmpty ? nil : $0 }
        self.agent = agent
        self.folder = folder.map { Self.clean($0, Self.folderLength) }.flatMap { $0.isEmpty ? nil : $0 }
        var names = items.map { Self.clean($0, Self.itemLength) }.filter { !$0.isEmpty }
        if names.count > Self.itemLimit {
            let more = names.count - (Self.itemLimit - 1)
            names = Array(names.prefix(Self.itemLimit - 1)) + ["+\(more) more"]
        }
        self.items = names
    }

    func record(_ decision: ApprovalRecord.Decision, on device: ApprovalRecord.Device?,
                at date: Date = Date()) -> ApprovalRecord {
        ApprovalRecord(id: UUID(), date: date, kind: kind, decision: decision, device: device,
                       caller: caller, agent: agent, folder: folder, items: items,
                       detail: detail.map { Self.clean($0, Self.detailLength) })
    }

    /// A run a repeat approval let through.
    func repeated(at date: Date = Date()) -> ApprovalRecord {
        var record = self.record(.approved, on: nil, at: date)
        record.repeated = true
        return record
    }

    /// The caller only when it can be told reliably: not for a detached process (launchd adopted
    /// it), a parent walk that didn't reach launchd, or a nearest parent whose executable path the
    /// kernel didn't give (its name would then come from its own argv[0]).
    static func caller(who: String, parents: Int, parentPathKnown: Bool, detached: Bool, chainCut: Bool) -> String? {
        guard parents > 0, parentPathKnown, !detached, !chainCut else { return nil }
        return who
    }

    private static func clean(_ text: String, _ limit: Int) -> String {
        ApprovalText.elideMiddle(ApprovalText.flatten(text), limit)
    }
}

/// Recent Approvals: the last `limit` approval requests, newest first, in one 0600 JSON file in
/// Keynod's data folder. A convenience for the user, not an audit log: any process running as the
/// user can edit or delete the file, and an approval doesn't show whether the command then worked.
final class ApprovalHistory {
    static let limit = 200
    /// Posted on the main queue after the list changed.
    static let didChange = Notification.Name("KeynodApprovalHistoryDidChange")

    private let url: URL
    private let queue = DispatchQueue(label: "keynod.approval-history")
    private var cache: [ApprovalRecord]?

    init(url: URL) { self.url = url }

    /// Newest first. Waits for entries still being written.
    var entries: [ApprovalRecord] { queue.sync { load() } }

    /// Returns at once: the entry is added and written on the history's own queue, so a slow disk
    /// never holds up the approval that is being answered.
    func record(_ record: ApprovalRecord) {
        queue.async {
            var list = self.load()
            list.insert(record, at: 0)
            if list.count > Self.limit { list.removeLast(list.count - Self.limit) }
            self.cache = list
            self.save(list)
            self.announce()
        }
    }

    func clear() {
        queue.sync {
            cache = []
            try? FileManager.default.removeItem(at: url)
        }
        announce()
    }

    private func announce() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didChange, object: self) }
    }

    /// A file that can't be read starts an empty list; an entry this version can't read is skipped.
    private func load() -> [ApprovalRecord] {
        if let cache { return cache }
        var list: [ApprovalRecord] = []
        if let data = try? Data(contentsOf: url), let decoded = try? Self.decoder.decode([Lossy].self, from: data) {
            list = Array(decoded.compactMap(\.record).prefix(Self.limit))
        }
        cache = list
        return list
    }

    /// Best effort: a list that can't be written never stands in the way of an approval. The new
    /// file is created 0600 next to the old one, then renamed over it, so it is never readable by others.
    private func save(_ list: [ApprovalRecord]) {
        guard let data = try? Self.encoder.encode(list) else { return }
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            NSLog("%@", "Keynod: could not save Recent Approvals: \(String(cString: strerror(errno)))")
            return
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.close()
            guard rename(temp.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            unlink(temp.path)
            NSLog("%@", "Keynod: could not save Recent Approvals: \(error)")
        }
    }

    private struct Lossy: Decodable {
        let record: ApprovalRecord?
        init(from decoder: Decoder) throws { record = try? ApprovalRecord(from: decoder) }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
