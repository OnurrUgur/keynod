import Verqod
import AppKit
import CryptoKit
import Darwin
import Foundation
import LocalAuthentication
import Security

/// Listens on `<data dir>/keynod.sock` for the `keynod` command.
/// Metadata calls (`list`) and plain fields are answered directly; concealed
/// values are released, and secrets created or deleted, only after a Touch ID
/// dialog naming the caller (or Face ID approval on the paired iPhone).
/// Every connection is checked twice: the peer's code signature
/// (`PeerIdentity`), then the request must arrive sealed with the channel key
/// (`SecureChannel`, `ChannelKey`).
final class CLIServer {
    static let shared = CLIServer()
    private let approvals = CLIApprovals()
    // Closed by Verqod while an update waits for running requests. It never
    // changes the channel or secret approval checks.
    let updateAdmission = UpdateAdmissionGate()
    private let requestLock = NSLock()
    private var requestLimit = SecretRequestLimit()
    private var started = false
    private(set) var isListening = false
    /// Set once, after the person approved opening the vault with an unfinished
    /// update. Read from connection threads.
    private let recoveryAccessLock = NSLock()
    private var recoveryAccess = false
    private var recoveryAccessGranted: Bool { recoveryAccessLock.withLock { recoveryAccess } }

    /// Verqod has opened admission again; the update marker stays.
    func grantRecoveryAccess() { recoveryAccessLock.withLock { recoveryAccess = true } }
    private var channelKey: SymmetricKey?

    /// What the keychain said when the channel key was set up. `.file` means it
    /// refused this build (-34018), so the Vault can't store secrets either;
    /// nil after `start()` means the CLI is unavailable (see `channelProblem`).
    private(set) var channelLocation: ChannelKey.Location?
    private(set) var channelProblem: String?

    var healthyForUpdate: Bool { isListening && channelLocation == .keychain && channelProblem == nil }

    var healthyProtectedContinuity:Bool {
        guard healthyForUpdate,let cached=channelKey,let current=try? ChannelKey.loadExistingProtected() else{return false}
        let challenge=Data("Keynod protected channel continuity".utf8)
        let mac=HMAC<SHA256>.authenticationCode(for:challenge,using:cached)
        return HMAC<SHA256>.isValidAuthenticationCode(mac,authenticating:challenge,using:current)
    }

    func start(startupMode:UpdateGuard.StartupMode = .normal) {
        guard !started else { return }
        started = true
        if startupMode == .normal {_ = PhoneLink.shared}
        signal(SIGPIPE, SIG_IGN)
        let dir = Store.dataDir
        if startupMode == .normal {Store.makeDataDir();chmod(dir.path,0o700)}
        // The channel key exists before anyone can connect.
        do {
            if startupMode.requiresExistingKeys {
                channelKey = try ChannelKey.loadExistingProtected()
                channelLocation = .keychain
            } else {
                let loaded = try ChannelKey.loadOrCreate()
                channelKey = loaded.key
                channelLocation = loaded.location
            }
        } catch {
            channelProblem = "\(error)"
            NSLog("%@", "Keynod CLI: not listening, no channel key: \(error)")
            return
        }
        let path = CLIProtocol.socketPath
        guard var addr = CLIProtocol.makeAddress(path) else {
            channelProblem="Socket path too long."
            NSLog("%@", "Keynod CLI: socket path too long: \(path)")
            return
        }
        // Another Keynod already answering here keeps the socket. Anything else
        // listening on the path is not trusted and loses it.
        switch CLIProtocol.connectVerified(to: path) {
        case .server(let probe):
            close(probe)
            NSLog("Keynod CLI: socket already in use by another Keynod, not listening")
            return
        case .foreign(let why):
            NSLog("%@", "Keynod CLI: replacing a socket held by another program (\(why))")
        case .none:
            break
        }
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { channelProblem="The local socket could not be created.";return }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let old = umask(0o177)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        umask(old)
        guard bound == 0, listen(fd, 16) == 0 else {
            channelProblem="The protected local listener could not start."
            NSLog("%@", "Keynod CLI: could not listen on \(path): \(String(cString: strerror(errno)))")
            close(fd)
            return
        }
        chmod(path, 0o600)
        isListening = true
        Thread.detachNewThread { [weak self] in
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 {
                    if errno == EINTR || errno == ECONNABORTED { continue }
                    return
                }
                _ = fcntl(client, F_SETFD, FD_CLOEXEC)
                DispatchQueue.global(qos: .userInitiated).async { self?.serve(client) }
            }
        }
    }

    // MARK: Connection

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        // Only the `keynod` command (this app's own binary) may talk here: same user,
        // and code that satisfies our designated requirement. Fails closed.
        let peer: PeerIdentity.Peer
        switch PeerIdentity.verify(fd) {
        case .success(let verified):
            peer = verified
        case .failure(let failure):
            if failure.otherUser { return }
            NSLog("%@", "Keynod CLI: refused a connection: \(failure)")
            let refusal = CLIResponse.failure("refused: \(failure); only the keynod command of this Keynod build may use this socket")
            if let data = try? JSONEncoder().encode(refusal) { _ = CLIProtocol.writeLine(fd, data) }
            return
        }

        // Then the channel: nothing that doesn't open with the channel key is processed or answered.
        // (The signature check alone can be raced: a process can write its request and then exec
        // the real binary in the same pid.)
        guard let key = channelKey else { return }
        let session: SecureChannel.Session
        let request: CLIRequest
        do {
            session = try SecureChannel.server(fd: fd, key: key)
            request = try JSONDecoder().decode(CLIRequest.self, from: try session.receive())
        } catch {
            NSLog("%@", "Keynod CLI: dropped a connection from process \(peer.pid): \(error)")
            return
        }

        guard let claimed = request.caller, claimed.pid == peer.pid else {
            let refusal = CLIResponse.failure("refused: the request's caller doesn't match the connection")
            if let data = try? JSONEncoder().encode(refusal) { try? session.send(data) }
            return
        }
        // Only authenticated requests are counted. Hold the permit until the
        // sealed response has been delivered or the connection fails; do not
        // interrupt a request mid-approval or while returning its result.
        guard UpdateGuard.admitsRequests(isClear: UpdateGuard.isClear,
                                         vaultAccessGranted: recoveryAccessGranted),
              let permit = updateAdmission.admit() else {
            let refusal = CLIResponse.failure("Keynod update or recovery has paused vault requests. Review the Keynod app before retrying.")
            if let data = try? JSONEncoder().encode(refusal) { try? session.send(data) }
            return
        }
        defer { updateAdmission.finish(permit) }
        let response = handle(request, caller: CallerInfo(peer: peer, claimed: claimed, admissionPermit: permit), connection: fd)
        if let data = try? JSONEncoder().encode(response) { try? session.send(data) }
    }

    private func handle(_ req: CLIRequest, caller: CallerInfo, connection: Int32) -> CLIResponse {
        // Questions and denials don't read the vault, so a vault problem must not stop them.
        if !["ask","deny","mapping"].contains(req.op),
           let problem=DispatchQueue.main.sync(execute:{Store.shared.loadProblem}) {
            return .failure(problem)
        }
        switch req.op {
        case "list": return list()
        case "create": return create(req, caller: caller, connection: connection)
        case "request": return requestSecret(req, caller: caller, connection: connection)
        case "delete": return delete(req, caller: caller, connection: connection)
        case "read": return read(req, caller: caller, connection: connection)
        case "ask": return question(req, caller: caller, connection: connection)
        case "allow": return allowMap(req, caller: caller, connection: connection)
        case "deny": return denyMap(caller: caller)
        case "mapping": return mappingStatus(caller: caller)
        default: return .failure("unknown operation \"\(req.op)\"")
        }
    }

    // MARK: Store access (main thread)

    private func secrets() -> [Secret] {
        DispatchQueue.main.sync { Store.shared.secrets }
    }

    /// Releases and deletions name secrets by `vault.json`; they wait until its seal checks (see `VaultSeal`).
    private func vaultTrusted() -> Bool {
        DispatchQueue.main.sync { Store.shared.trusted }
    }

    static let untrustedMessage = "refused: Keynod's list of secrets (vault.json) changed outside the app or has no seal, "
        + "so an approval might name the wrong secret. Open Keynod and choose Keynod \u{203A} Trust Current Vault\u{2026} "
        + "once you've checked the list."

    private func list() -> CLIResponse {
        let iso = ISO8601DateFormatter()
         let items = secrets().map { secret in
            CLISecret(id: secret.id.uuidString, title: secret.title, details: secret.details, tags: secret.tags,
                      updatedAt: iso.string(from: secret.updatedAt), fields: secret.fields.map {
                CLIField(label: $0.label, concealed: $0.concealed, value: $0.concealed ? nil : $0.value, filename: $0.filename)
            })
        }
        return CLIResponse(ok: true, secrets: items)
    }

    // MARK: Creating secrets

    private func create(_ req: CLIRequest, caller: CallerInfo, connection: Int32) -> CLIResponse {
        guard caller.complete else { return .failure(CallerInfo.incompleteMessage) }
        // `keynod import` sends its fields here too. The dialog names the file the values came
        // from, taken from the caller's own arguments (read from the kernel), not from the request.
        let importing = req.purpose == "import"
        guard req.purpose == nil || importing else { return .failure("unknown purpose \"\(req.purpose ?? "")\"") }
        var source: String?
        if importing {
            guard let file = ApprovalText.importSource(argv: caller.argv, cwd: caller.cwd ?? "", home: NSHomeDirectory(),
                                                       realpath: ProcInfo.realPath),
                  ApprovalText.pathDisplaysFaithfully(file) else {
                return .failure("refused: the file to import doesn't match the command line")
            }
            source = file
        }
        let title = (req.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let details = (req.details ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let items = req.fields ?? []
        guard !title.isEmpty else { return .failure("missing title") }
        guard !title.contains("\n") else { return .failure("the title can't contain a line break") }
        for f in items {
            guard !f.label.trimmingCharacters(in: .whitespaces).isEmpty else { return .failure("empty field label") }
            if f.concealed, (f.data?.count ?? 0) > AppModel.maxFileSize {
                return .failure("\(f.label) is larger than 1 MB")
            }
        }

        let existing = secrets()
        if Self.contains(title, in: existing) {
            return .failure("a secret titled \"\(title)\" already exists; `keynod secret add` never changes existing secrets")
        }
        for f in items where !f.concealed && f.label.lowercased() == "key id" {
            let keyID = (f.value ?? "").trimmingCharacters(in: .whitespaces)
            if let dup = existing.first(where: { secret in
                secret.fields.contains { !$0.concealed && $0.label.lowercased() == "key id"
                    && ($0.value ?? "").trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(keyID) == .orderedSame }
            }) {
                return .failure("Key ID \(keyID) is already stored in \"\(dup.title)\" [\(dup.id.uuidString)]")
            }
        }

        let labels = items.map(\.label).joined(separator: ", ")
        let what = "(\(labels.isEmpty ? "no fields" : labels))"
        // `keynod import --plain`: which variables will be readable without an approval comes first, in full.
        let readable = importing ? items.filter { !$0.concealed }.map(\.label) : []
        let named = "\(title) \(what)"
        // What the Touch ID text says; nil when it hasn't room for all of it, and Keynod's window lists every field.
        let dialog = readable.isEmpty ? (ApprovalText.fieldsFit([named]) ? named : nil)
            : ApprovalText.importNames(title: title, count: items.count, readable: readable)?.joined(separator: ", ")
        let fieldNames = readable.map { "\(title)/\($0) (readable without approval)" }
            + items.filter { readable.isEmpty || $0.concealed }.map { "\(title)/\($0.label)" }
        let summary = (readable.isEmpty ? "" : "readable without approval: \(readable.joined(separator: ", ")); ")
            + "new secret \"\(title)\" \(what)"
        let asker = Asker(caller: caller, purpose: importing ? "import" : "secret add", target: source)
        guard let ask = Self.ask(kind: "create", caller: caller, asker: asker, verb: "create",
                                 what: dialog, names: items.isEmpty ? [title] : fieldNames, summary: summary) else {
            return .failure(ApprovalDetails.refusal(names: items.count, importing: importing))
        }
        let note = Self.note(importing ? .import : .create, caller: caller, asker: asker, items: [named])
        let approval: CLIApproval
        do {
            approval = try approvals.authorize(ask, graceKey: nil, note: note,
                                               admission: updateAdmission, permit: caller.admissionPermit,
                                               abandoned: { CLIProtocol.peerClosed(connection) })
        } catch {
            return .failure(Self.describe(error, label: nil))
        }
        defer { approval.invalidate() }

        var fields: [SecretField] = []
        var values: [UUID: Data] = [:]
        for f in items {
            if f.concealed {
                let field = SecretField(label: f.label, concealed: true, filename: f.filename)
                fields.append(field)
                values[field.id] = f.data ?? Data()
            } else {
                fields.append(SecretField(label: f.label, value: f.value ?? ""))
            }
        }
        let text = details.isEmpty ? title : title + "\n" + details
        let result: Result<Secret, Error> = DispatchQueue.main.sync {
            Result { try Store.shared.addSecret(title:text,fields:fields,values:values,admittedParent:caller.admissionPermit) }
        }
        switch result {
        case .success(let secret): return CLIResponse(ok: true, message: "created \(secret.title) [\(secret.id.uuidString)]")
        case .failure(let error): return .failure("could not create the secret: \(error)")
        }
    }

    // MARK: A key an agent asks for

    /// Opens Keynod's window for a key the caller names, and answers only how that ended
    /// (`SecretRequest.Outcome`): the value goes from the window to the Vault, and nothing about it
    /// is ever in a response. The iPhone isn't asked: the key is typed on this Mac.
    private func requestSecret(_ req: CLIRequest, caller: CallerInfo, connection: Int32) -> CLIResponse {
        guard caller.complete else { return .failure(CallerInfo.incompleteMessage) }
        let asked: SecretRequest
        do {
            asked = try SecretRequest(title: req.title, field: req.fields?.first?.label, reason: req.summary)
        } catch {
            return .failure("\(error)")
        }
        guard !Self.contains(asked.title, in: secrets()) else { return .failure(SecretRequest.alreadyExists(asked.title)) }
        if let refusal = requestLock.withLock({ requestLimit.open(at: Date()) }) { return .failure(refusal) }

        let asker = Asker(caller: caller, purpose: "secret request")
        let note = Self.note(.request, caller: caller, asker: asker, items: [asked.reference])
        let window = SecretRequestWindow(asked, who: Self.oneLine(asker.who, 80), folder: Self.oneLine(asker.cwd, 200, keepEnd: true))
        let outcome = answer(to:asked,in:window,connection:connection,permit:caller.admissionPermit)
        window.close()
        requestLock.withLock { requestLimit.close(outcome, at: Date()) }
        switch outcome {
        case .stored: ApprovalHistory.shared.record(note.record(.approved, on: .mac))
        case .declined: ApprovalHistory.shared.record(note.record(.denied, on: .mac))
        case .timedOut: ApprovalHistory.shared.record(note.record(.expired, on: nil))
        case .withdrawn: ApprovalHistory.shared.record(note.record(.withdrawn, on: nil))
        }
        return CLIResponse(ok: true, outcome: outcome.rawValue)
    }

    private func answer(to asked:SecretRequest,in window:SecretRequestWindow,connection:Int32,permit:UpdateAdmissionGate.Request)->SecretRequest.Outcome {
        let deadline = Date().addingTimeInterval(SecretRequest.timeout)
        func over() -> SecretRequest.Outcome? {
            if CLIProtocol.peerClosed(connection) { return .withdrawn }
            return Date() >= deadline ? .timedOut : nil
        }
        while true {
            switch window.next(within: 1) {
            case .decline:
                return .declined
            case .add(let value):
                do {
                    try approvals.confirmOnMac("add \u{201C}\(asked.reference)\u{201D} to your Vault",
                                               abandoned: { over() != nil || window.isDeclined })
                    try store(value,for:asked,permit:permit)
                    return .stored
                } catch {
                    if let ended = over() { return ended }
                    let cancelled = (error as? LAError)?.code == .userCancel
                    window.tryAgain(cancelled ? "Not added yet. Try again, or decline." : "Not added: \(error)")
                }
            case nil:
                if let ended = over() { return ended }
            }
        }
    }

    /// A new secret, always: another one may have taken the title while the window was open.
    private func store(_ value:Data,for asked:SecretRequest,permit:UpdateAdmissionGate.Request)throws {
        let field = SecretField(label: asked.field, concealed: true)
        try DispatchQueue.main.sync {
            guard !Self.contains(asked.title, in: Store.shared.secrets) else {
                throw CLIError(SecretRequest.alreadyExists(asked.title))
            }
            _ = try Store.shared.addSecret(title:asked.title,fields:[field],values:[field.id:value],admittedParent:permit)
        }
    }

    private static func contains(_ title: String, in secrets: [Secret]) -> Bool {
        secrets.contains { CLIRef.normalize($0.title) == CLIRef.normalize(title) }
    }

    // MARK: Deleting secrets

    private static let maxDeletes = 20

    private func delete(_ req: CLIRequest, caller: CallerInfo, connection: Int32) -> CLIResponse {
        guard caller.complete else { return .failure(CallerInfo.incompleteMessage) }
        guard vaultTrusted() else { return .failure(Self.untrustedMessage) }
        let names = (req.refs ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !names.isEmpty else { return .failure("nothing to delete: name a secret by its id or its full title") }
        guard names.count <= Self.maxDeletes else { return .failure("at most \(Self.maxDeletes) secrets can be deleted in one call") }

        let existing = secrets()
        var targets: [Secret] = []
        for name in names {
            switch SecretLookup.exact(name, in: existing) {
            case .success(let secret): if !targets.contains(where: { $0.id == secret.id }) { targets.append(secret) }
            case .failure(let failure): return .failure(failure.message)
            }
        }

        let titles = targets.map(\.title).joined(separator: ", ")
        let what = targets.count == 1 ? "\"\(titles)\"" : "\(targets.count) secrets: \(titles)"
        let asker = Asker(caller: caller, purpose: "secret delete")
        guard let ask = Self.ask(kind: "delete", caller: caller, asker: asker, verb: "permanently delete",
                                 what: ApprovalText.fieldsFit([what]) ? what : nil, names: targets.map(\.title),
                                 summary: "delete \(what)") else {
            return .failure(ApprovalDetails.refusal(names: targets.count))
        }
        let note = Self.note(.delete, caller: caller, asker: asker, items: targets.map(\.title))
        let approval: CLIApproval
        do {
            approval = try approvals.authorize(ask, graceKey: nil, note: note,
                                               admission: updateAdmission, permit: caller.admissionPermit,
                                               abandoned: { CLIProtocol.peerClosed(connection) })
        } catch {
            return .failure(Self.describe(error, label: nil))
        }
        defer { approval.invalidate() }

        let deleted: [Secret] = DispatchQueue.main.sync {
            targets.filter { target in
                guard let secret = Store.shared.secret(target.id) else { return false }
                if AppModel.shared.selection == secret.id { AppModel.shared.selection = nil }
                return Store.shared.delete(secret.id,admittedParent:caller.admissionPermit)
            }
        }
        guard !deleted.isEmpty else { return .failure("nothing was deleted: the secrets are already gone") }
        let lines = deleted.map { "  \($0.title) [\($0.id.uuidString)]" }.joined(separator: "\n")
        return CLIResponse(ok: true, message: "deleted \(deleted.count) secret\(deleted.count == 1 ? "" : "s"):\n\(lines)")
    }

    // MARK: Questions for the phone

    private final class Answer {
        private let lock = NSLock()
        private let ready = DispatchSemaphore(value: 0)
        private var value: QuestionResult?

        func set(_ result: QuestionResult) {
            lock.withLock { value = result }
            ready.signal()
        }

        func wait(seconds: TimeInterval) -> QuestionResult? {
            guard ready.wait(timeout: .now() + seconds) == .success else { return nil }
            ready.signal()
            return lock.withLock { value }
        }
    }

    private func question(_ req: CLIRequest, caller: CallerInfo, connection: Int32) -> CLIResponse {
        guard let kind = req.kind, Link.questionKinds.contains(kind) else { return .failure("unknown question kind") }
        let link = PhoneLink.shared
        let onlyRemote = req.requireRemote == true
        if onlyRemote && !link.isRemote { return CLIResponse(ok: true, outcome: "skipped") }

        // Question texts (Bash commands, Claude's last message) go to iCloud and a push
        // notification. Invisible characters go first (so none can split a secret), then
        // secrets Key Catcher recognises are replaced, then the text is shortened and signed.
        // Best effort; see SECURITY.md.
        let asker = Asker(caller: caller, purpose: "ask")
        let who = Self.oneLine(asker.who, 80)
        let cwd = Self.oneLine(asker.cwd, 200, keepEnd: true)
        let command = Self.oneLine(Self.redacted(req.command ?? ""), 160)
        let summary = Self.oneLine(Self.redacted(req.summary ?? ""), 400)
        let body = Self.readable(Self.redacted(req.body ?? "", keepLineBreaks: true), limit: 4000)
        let options = (req.options ?? []).prefix(8).map { Self.oneLine(Self.redacted($0), 60) }.filter { !$0.isEmpty }
        let input = ["text", "code"].contains(req.input ?? "") ? req.input : nil
        let timeout = min(max(req.timeout ?? 30 * 60, 5), Link.questionTTL)
        let images = QuestionImages.jpegs(paths: req.images ?? [])
        // Only a name from the known list, never the caller's own text. Claude Code is the default on the phone.
        let agent = req.agent.flatMap(ClaudeHooks.Agent.init(rawValue:)).flatMap { $0 == .claude ? nil : $0.name }

        let answer = Answer()
        let task = Task.detached(priority: .userInitiated) {
            if Task.isCancelled {
                answer.set(.unavailable("withdrawn"))
                return
            }
            answer.set(await link.question(kind: kind, who: who, command: command, cwd: cwd, summary: summary,
                                           body: body.isEmpty ? nil : body, options: options.isEmpty ? nil : options,
                                           input: input, images: images, agent: agent, timeout: timeout))
        }
        var skipped = false
        var result: QuestionResult?
        while result == nil {
            result = answer.wait(seconds: 1)
            if result != nil || task.isCancelled { continue }
            if onlyRemote && !link.isRemote {
                skipped = true
                task.cancel()
            } else if CLIProtocol.peerClosed(connection) {
                task.cancel()
            }
        }

        if skipped { return CLIResponse(ok: true, outcome: "skipped") }
        switch result! {
        case .allowed: return CLIResponse(ok: true, outcome: "allowed")
        case .denied: return CLIResponse(ok: true, outcome: "denied")
        case .answered(let choice, let text): return CLIResponse(ok: true, text: text, outcome: "answered", choice: choice)
        case .timedOut: return CLIResponse(ok: true, outcome: "timedOut")
        case .unavailable(let why): return CLIResponse(ok: true, message: why, outcome: "unavailable")
        }
    }

    /// Text for a phone screen: line breaks and tabs stay, control, invisible and
    /// bidi characters go (`ApprovalText.sanitize`); at most `limit` characters.
    private static func readable(_ text: String, limit: Int) -> String {
        let trimmed = ApprovalText.sanitize(text, keepLineBreaks: true).trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > limit ? String(trimmed.prefix(limit - 1)) + "\u{2026}" : trimmed
    }

    /// Sanitized first, then redacted, so a zero-width character can't hide a secret from Key Catcher.
    static func redacted(_ text: String, keepLineBreaks: Bool = false) -> String {
        KeyCatcher.redact(ApprovalText.sanitize(text, keepLineBreaks: keepLineBreaks))
    }

    // MARK: Reading values

    private func read(_ req: CLIRequest, caller: CallerInfo, connection: Int32) -> CLIResponse {
        let purpose = req.purpose ?? ""
        guard ["run", "inject", "get"].contains(purpose), let kind = ApprovalRecord.Kind(rawValue: purpose) else {
            return .failure("unknown purpose \"\(purpose)\"")
        }
        let refs = req.refs ?? []
        guard !refs.isEmpty else { return .failure("no references given") }
        guard caller.complete else { return .failure(CallerInfo.incompleteMessage) }
        guard vaultTrusted() else { return .failure(Self.untrustedMessage) }
        // Arguments the dialog would show differently from how they run (invisible or control characters).
        if purpose == "run", !ApprovalText.argumentsDisplayFaithfully(caller.argv) {
            return .failure("refused: an argument of the command contains invisible or control characters, "
                + "so the approval couldn't show it as it would run")
        }
        // What the approval will show must be what the command does.
        if purpose == "run", caller.programIdentity == nil
            || !ApprovalText.runMatches(argv: caller.argv, exec: caller.exec, found: caller.execFound,
                                        cwd: caller.cwd ?? "", realpath: ProcInfo.realPath) {
            return .failure("refused: the program to run doesn't match the command line")
        }
        if purpose == "inject" {
            guard let target = caller.target,
                  ApprovalText.destinationMatches(argv: caller.argv, flag: "--to", target: target, cwd: caller.cwd ?? "",
                                                  home: NSHomeDirectory(), realpath: ProcInfo.realPath) else {
                return .failure("refused: the destination doesn't match the command line")
            }
            guard ApprovalText.pathDisplaysFaithfully(target) else {
                return .failure("refused: the destination path contains invisible or control characters, "
                    + "so the approval couldn't show it as it would be written")
            }
        }

        // A run without --env or --file takes its variables from a project mapping (keynod.toml),
        // which releases nothing until the user allowed that file's exact contents (`keynod allow`).
        if purpose == "run", caller.mapping != nil || ApprovalText.runSeparator(caller.argv) == 2 {
            guard let mapping = caller.mapping, ApprovalText.runSeparator(caller.argv) == 2 else {
                return .failure("refused: a project mapping is used only by `keynod run` without --env or --file")
            }
            guard MapTrust.shared.allowance(path: mapping, digest: caller.mappingDigest ?? "") != nil else {
                return .failure(Self.mappingNotAllowed(mapping))
            }
        } else if caller.mapping != nil {
            return .failure("refused: a project mapping is used only by `keynod run` without --env or --file")
        }

        if purpose == "get" && (caller.fromAgent || caller.detached) {
            return .failure("refused: called from a Claude session, keynod mcp or a detached process "
                + "\u{2014} use `keynod run` or `keynod inject`, or run it from your own terminal")
        }

        let all = secrets()
        var targets: [(ref: String, secret: Secret, field: SecretField)] = []
        do {
            for ref in refs {
                let hit = try CLIRef.resolve(ref, in: all)
                targets.append((ref, hit.secret, hit.field))
            }
        } catch {
            return .failure("\(error)")
        }

        let concealed = targets.filter { $0.field.concealed }
        var approval: CLIApproval?
        /// Values a repeat approval already opened.
        var opened: [UUID: Data] = [:]
        if !concealed.isEmpty {
            let asker = Asker(caller: caller, purpose: purpose)
            var seen = Set<UUID>()
            let unique = concealed.filter { seen.insert($0.field.id).inserted }
            let release = unique.map { (id: $0.field.id, secret: $0.secret.title, label: $0.field.label) }
            let fields = unique.map { ApprovalText.FieldName(secret: $0.secret.title, label: $0.field.label) }
            // Every field must show in full: in the Touch ID text, else in Keynod's own window. One exception:
            // keys of a mapping file whose whole list the user looked through when allowing exactly these contents.
            var what: String?
            if ApprovalText.fieldsFit(fields) {
                what = ApprovalText.fieldList(fields, budget: ApprovalText.fieldBudget)
            } else if let mapping = caller.mapping,
                      let reviewed = MapTrust.shared.covering(path: mapping, digest: caller.mappingDigest ?? "", fields: concealed.map {
                          MapGrants.Reviewed(ref: $0.ref, field: $0.field.id, secret: $0.secret.title, label: $0.field.label)
                      }) {
                what = ApprovalText.reviewedFields(fields, mapping: ApprovalText.tilde(reviewed, home: NSHomeDirectory()))
            }
            // Arguments (or the inject destination) must show in full too; nothing may hide behind "…".
            guard let ask = Self.ask(kind: purpose, caller: caller, asker: asker, verb: "read", what: what,
                                     names: fields.map(\.full),
                                     summary: Self.summary(of: concealed.map { (secret: $0.secret, field: $0.field) }),
                                     fields: release) else { return .failure(ApprovalDetails.refusal(names: fields.count)) }
            // "get" always prompts fresh. run and inject skip the prompt only for the very same
            // command line, environment, program or destination, directory and anchor (see graceAnchor).
            let key = ApprovalText.graceKey(purpose: purpose, cwd: caller.cwd, fields: concealed.map { $0.field.id.uuidString },
                                            argv: caller.argv, environment: caller.environment,
                                            extra: [caller.exec, caller.execFound, caller.programIdentity, caller.target,
                                                    caller.mapping.map { "map:" + $0 },
                                                    caller.mappingDigest.map { "map-digest:" + $0 }].compactMap { $0 },
                                            anchor: caller.graceAnchor)
            let names = fields.map(\.full)
            var note = Self.note(kind, caller: caller, asker: asker, items: names)
            // What a repeat approval would cover, or is checked against. Only `run` can have one.
            let repeatable = purpose != "run" ? nil : RepeatScope(
                anchor: caller.repeatAnchor, cwd: caller.cwd, argv: caller.argv,
                fields: concealed.map { $0.field.id.uuidString },
                program: [caller.exec, caller.execFound, caller.programIdentity, caller.mapping, caller.mappingDigest],
                environment: caller.variables
            ).map { RepeatApprovals.Candidate(scope: $0, command: asker.command.full, folder: asker.cwd, who: asker.who, items: names) }
            while true {
                do {
                    // A command stopped while its dialog is up (timeout, cancel, Ctrl-C) withdraws the request.
                    approval = try approvals.authorize(ask, graceKey: purpose == "get" ? nil : key, repeatable: repeatable, note: note,
                                                       admission: updateAdmission, permit: caller.admissionPermit,
                                               abandoned: { CLIProtocol.peerClosed(connection) })
                } catch {
                    return .failure(Self.describe(error, label: nil))
                }
                guard case .repeated(_, let id)? = approval else { break }
                do {
                    for target in unique { opened[target.field.id] = try Self.value(of: target.field, approval: approval) }
                    ApprovalHistory.shared.record(note.repeated())
                    break
                } catch {
                    // It no longer opens the keys: it ends here, and this run asks like any other.
                    opened = [:]
                    RepeatApprovals.shared.stop(id)
                    note.detail = "Asked again: the repeat approval could no longer open the keys"
                }
            }
        }

        var values: [CLIValue] = []
        for t in targets {
            let data: Data
            if t.field.concealed {
                do {
                    data = try opened[t.field.id] ?? Self.value(of: t.field, approval: approval)
                } catch {
                    if purpose == "get" { approval?.invalidate() }
                    return .failure(Self.describe(error, label: t.field.label))
                }
            } else {
                data = Data((t.field.value ?? "").utf8)
            }
            values.append(CLIValue(ref: t.ref, label: t.field.label, concealed: t.field.concealed,
                                   filename: t.field.filename, data: data))
        }
        if purpose == "get" { approval?.invalidate() }
        var response = CLIResponse(ok: true, values: values)
        if case .repeated? = approval { response.repeated = true }
        return response
    }

    // MARK: Project mappings (keynod.toml)

    private static let allowVerb = "let it request"

    private static func mappingNotAllowed(_ path: String) -> String {
        "refused: \(ApprovalText.tilde(path, home: NSHomeDirectory())) isn't allowed, or it changed since it was allowed. "
            + "Read it, then run `keynod allow` in your own terminal (not through an AI agent) to let it request secrets."
    }

    /// `keynod allow`: trusts one mapping file, by real path and the digest of its bytes, after an
    /// approval naming the file and every reference in it. Always asks. Refused inside Claude Code:
    /// an agent could edit the mapping and then ask to allow its own change.
    ///
    /// A file the dialog can't name in full is listed line by line in Keynod's own window first (or on the
    /// iPhone's card in Remote Mode, when it fits there). What the user saw is kept with the allowance.
    private func allowMap(_ req: CLIRequest, caller: CallerInfo, connection: Int32) -> CLIResponse {
        guard caller.complete else { return .failure(CallerInfo.incompleteMessage) }
        guard !caller.fromAgent, !caller.detached else {
            return .failure("refused: called from a Claude session, keynod mcp or a detached process "
                + "\u{2014} read the mapping and run `keynod allow` in your own terminal")
        }
        guard let path = caller.mapping, path.hasPrefix("/"), ApprovalText.pathDisplaysFaithfully(path),
              let digest = caller.mappingDigest, ProjectMap.isDigest(digest) else {
            return .failure("refused: no project mapping file named")
        }
        let entries = req.mapped ?? []
        guard !entries.isEmpty else { return .failure("the mapping names no secrets") }
        guard entries.allSatisfy({ ProjectMap.isValidName($0.name) && ApprovalText.pathDisplaysFaithfully($0.ref) }) else {
            return .failure("refused: a reference holds invisible or control characters")
        }
        let shown = ApprovalText.tilde(path, home: NSHomeDirectory())
        let asker = Asker(caller: caller, purpose: "allow", target: path)
        let all = secrets()
        let review = MapReview(file: shown, who: asker.who, rows: entries.enumerated().map { index, entry in
            let hit = try? CLIRef.resolve(entry.ref, in: all)
            return MapReview.Row(id: index, name: entry.name, ref: entry.ref, isFile: entry.isFile, hit: hit.map {
                MapReview.Hit(field: $0.field.id, secret: $0.secret.title, label: $0.field.label, concealed: $0.field.concealed)
            })
        })
        let inWindow = review.needsWindow
        let onPhone = review.fitsPhone(redact: KeyCatcher.redact)
        var what = ApprovalText.fieldList(review.refs.map(ApprovalText.FieldName.init(reference:)), budget: ApprovalText.fieldBudget)
        if inWindow {
            // The window names fields as vault.json does, so the list must be the user's own.
            guard vaultTrusted() else { return .failure(Self.untrustedMessage) }
            guard onPhone || !PhoneLink.shared.isRemote else {
                return .failure("refused: this file maps more than the iPhone's card can show in full. Turn Remote Mode off "
                    + "and run `keynod allow` at your Mac, where Keynod's window lists everything.")
            }
            what = "the \(review.rows.count) variables listed in Keynod's window"
        }
        guard ApprovalText.commandFits(command: asker.command, who: asker.who, cwd: asker.cwd, verb: Self.allowVerb,
                                       what: what) else {
            return .failure("refused: the mapping file's path is too long to show in full in the approval dialog")
        }
        var ask = Self.ask(kind: "allow", reason: Self.reason(asker, verb: Self.allowVerb, what: what),
                           asker: asker, summary: inWindow ? review.summary : "let \(shown) request " + what)
        if inWindow {
            ask.review = review
            ask.macOnly = !onPhone
        }
        let approval: CLIApproval
        do {
            approval = try approvals.authorize(ask, graceKey: nil,
                                               note: Self.note(.allow, caller: caller, asker: asker, items: review.refs),
                                               admission: updateAdmission, permit: caller.admissionPermit,
                                               abandoned: { CLIProtocol.peerClosed(connection) })
        } catch {
            return .failure(Self.describe(error, label: nil))
        }
        defer { approval.invalidate() }
        do {
            try MapTrust.shared.allow(path: path, digest: digest, reviewed: inWindow ? review.reviewed : nil)
        } catch {
            return .failure("could not keep the allowance: \(error)")
        }
        return CLIResponse(ok: true, message: "allowed \(shown): `keynod run -- <command>` here may now request these "
            + "secrets (a run still needs its own approval; a change to the file needs a new `keynod allow`)")
    }

    /// `keynod deny`: takes an allowance away. No approval: it only removes trust.
    private func denyMap(caller: CallerInfo) -> CLIResponse {
        guard let path = caller.mapping, path.hasPrefix("/") else { return .failure("refused: no project mapping file named") }
        let shown = ApprovalText.tilde(path, home: NSHomeDirectory())
        do {
            let removed = try MapTrust.shared.deny(path: path)
            if case .mainCheckout(let folder)? = MapTrust.shared.allowance(path: path, digest: caller.mappingDigest ?? "") {
                return CLIResponse(ok: true, message: (removed ? "denied \(shown) itself" : "\(shown) wasn't allowed itself")
                    + ", but the main checkout of this git worktree, \(ApprovalText.tilde(folder, home: NSHomeDirectory())), "
                    + "is allowed with the same contents, and that covers this file; run `keynod deny` there to deny both")
            }
            return CLIResponse(ok: true, message: removed ? "denied \(shown): `keynod run` won't use it until it is allowed again"
                                                          : "\(shown) wasn't allowed")
        } catch {
            return .failure("could not update the allowed mappings: \(error)")
        }
    }

    /// `keynod mapping` (and `keynod mcp`'s mapping_status): whether a mapping file is allowed with
    /// exactly the contents the command read. No approval: it releases nothing and changes nothing.
    private func mappingStatus(caller: CallerInfo) -> CLIResponse {
        guard let path = caller.mapping, path.hasPrefix("/"), let digest = caller.mappingDigest,
              ProjectMap.isDigest(digest) else {
            return .failure("refused: no project mapping file named")
        }
        var response = CLIResponse(ok: true)
        let allowance = MapTrust.shared.allowance(path: path, digest: digest)
        response.allowed = allowance != nil
        if case .mainCheckout(let folder)? = allowance {
            response.allowedThrough = ApprovalText.tilde(folder, home: NSHomeDirectory())
        }
        return response
    }

    private static func value(of field: SecretField, approval: CLIApproval?) throws -> Data {
        guard case .phone(let keys)? = approval else {
            var context: LAContext?
            switch approval {
            case .mac(let approved)?, .repeated(let approved, _)?: context = approved
            default: break
            }
            return try Vault.get(field.id, reason: "read \(field.label)", context: context)
        }
        guard let key = keys[field.id] else { throw LinkError.missingKeys }
        return try PhoneLink.shared.open(field: field.id, key: key)
    }

    private static func summary(of fields: [(secret: Secret, field: SecretField)]) -> String {
        var order: [UUID] = []
        var titles: [UUID: String] = [:]
        var labels: [UUID: [String]] = [:]
        for (secret, field) in fields {
            if titles[secret.id] == nil { order.append(secret.id); titles[secret.id] = secret.title }
            if !labels[secret.id, default: []].contains(field.label) { labels[secret.id, default: []].append(field.label) }
        }
        return order.map { "\(titles[$0] ?? ""): \((labels[$0] ?? []).joined(separator: ", "))" }.joined(separator: "; ")
    }

    private static func describe(_ error: Error, label: String?) -> String {
        if let e = error as? LinkError {
            switch e {
            case .denied: return "denied on iPhone"
            case .expired: return "not approved: the iPhone request expired"
            default: return e.description
            }
        }
        if let e = error as? LAError, [.userCancel, .appCancel, .systemCancel, .authenticationFailed].contains(e.code) {
            return "denied"
        }
        if let e = error as? Vault.Failure {
            if e.status == errSecItemNotFound { return "\(label ?? "field") has no value yet" }
            if e.status == errSecUserCanceled || e.status == errSecAuthFailed { return "denied" }
        }
        return "\(error)"
    }

    private struct Asker {
        let command: CommandText
        let who: String
        let cwd: String

        /// `command` is the whole command line, read from the kernel for the
        /// verified caller, with the program and destination the command
        /// reported (and the app checked); it is shortened only where it is shown.
        init(caller: CallerInfo, purpose: String, target: String? = nil) {
            let home = NSHomeDirectory()
            command = ApprovalText.command(purpose: purpose, argv: caller.argv, home: home,
                                           exec: caller.exec, target: target ?? caller.target)
            who = ApprovalText.who(parents: caller.chain.map(\.display), parentPID: caller.parentPID, fromClaude: caller.fromClaude)
            cwd = ApprovalText.tilde(caller.cwd ?? "", home: home)
        }
    }

    private static func reason(_ asker: Asker, verb: String, what: String) -> String {
        ApprovalText.reason(command: asker.command, who: asker.who, cwd: asker.cwd, verb: verb, what: what)
    }

    /// What Recent Approvals will list for this request: names, the folder and the caller as the
    /// dialog names it (Unknown when it can't be told reliably), never arguments or values.
    private static func note(_ kind: ApprovalRecord.Kind, caller: CallerInfo, asker: Asker, items: [String]) -> ApprovalNote {
        ApprovalNote(kind: kind,
                     caller: ApprovalNote.caller(who: asker.who, parents: caller.chain.count,
                                                 parentPathKnown: caller.chain.first?.path != nil,
                                                 detached: caller.detached, chainCut: caller.chainCut),
                     agent: caller.fromAgent,
                     folder: asker.cwd, items: items)
    }

    /// The approval for a request, shown in the Touch ID text when that has room for all of it, and
    /// otherwise in Keynod's own window (or whole on the iPhone's card). `what` words what the approval
    /// covers for the Touch ID text, nil when it can't say it in full; `names` is all of it, for the
    /// window. Nil when it is too much to show anywhere.
    private static func ask(kind: String, caller: CallerInfo, asker: Asker, verb: String, what: String?, names: [String],
                            summary: String, fields: [(id: UUID, secret: String, label: String)] = []) -> ApprovalAsk? {
        let fits = what.map {
            ApprovalText.commandFits(command: asker.command, who: asker.who, cwd: asker.cwd, verb: verb, what: $0)
        } ?? false
        let details = ApprovalDetails.make(kind: kind, argv: caller.argv, command: asker.command, exec: caller.exec,
                                           cwd: caller.cwd ?? "", who: asker.who, folder: asker.cwd, items: names)
        guard fits || details.fits else { return nil }
        // Only read when it fits; the window's own password button has a text of its own.
        let reason = Self.reason(asker, verb: verb, what: what ?? details.title)
        var request = Self.ask(kind: kind, reason: reason, asker: asker, summary: summary, fields: fields, whole: !fits)
        request.details = details
        request.needsWindow = !fits
        return request
    }

    /// `whole`: the iPhone's copy isn't shortened anywhere, because the Touch ID text couldn't show everything.
    private static func ask(kind: String, reason: String, asker: Asker, summary: String,
                            fields: [(id: UUID, secret: String, label: String)] = [], whole: Bool = false) -> ApprovalAsk {
        // `fullCommand` and `fullSummary` stay uncut: the iPhone's copy is redacted before it is shortened.
        return ApprovalAsk(kind: kind, reason: reason, who: oneLine(asker.who, whole ? .max : 80),
                           command: asker.command.render(160),
                           cwd: oneLine(asker.cwd, whole ? .max : 200, keepEnd: true), summary: oneLine(summary, 400),
                           fields: fields.map { (id: $0.id, secret: ApprovalText.flatten($0.secret), label: ApprovalText.flatten($0.label)) },
                           fullCommand: asker.command, fullSummary: summary)
    }

    private static func oneLine(_ text: String, _ limit: Int, keepEnd: Bool = false) -> String {
        let line = ApprovalText.flatten(text)
        guard line.count > limit else { return line }
        return keepEnd ? "\u{2026}" + String(line.suffix(limit - 1)) : String(line.prefix(limit - 1)) + "\u{2026}"
    }
}

// MARK: - Approvals

enum CLIApproval {
    case mac(LAContext)
    case phone([UUID: SymmetricKey])
    /// A repeat approval, by its id in `RepeatApprovals`: nobody was asked, and its context never prompts.
    case repeated(LAContext, id: UUID)

    func invalidate() { if case .mac(let context) = self { context.invalidate() } }
}

final class CLIApprovals {
    static let grace: TimeInterval = 5 * 60

    private let lock = NSLock()
    private let promptLock = NSLock()
    private var grants: [String: (approval: CLIApproval, expires: Date, scope: RepeatScope?)] = [:]

    init() {
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: nil
        ) { [weak self] _ in self?.dropAll() }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: nil
        ) { [weak self] _ in self?.dropAll() }
        RepeatApprovals.shared.dropWindow = { [weak self] in self?.drop($0) }
    }

    func dropAll() {
        lock.lock(); defer { lock.unlock() }
        grants.values.forEach { $0.approval.invalidate() }
        grants.removeAll()
        RepeatApprovals.shared.stopAll()
    }

    /// Ends the 5-minute window of one request, when a repeat approval of it starts or stops.
    private func drop(_ scope: RepeatScope) {
        lock.lock(); defer { lock.unlock() }
        for (key, grant) in grants where grant.scope == scope {
            grant.approval.invalidate()
            grants[key] = nil
        }
    }

    private func grant(for key: String) -> CLIApproval? {
        lock.lock(); defer { lock.unlock() }
        guard let g = grants[key] else { return nil }
        if g.expires > Date() { return g.approval }
        g.approval.invalidate()
        grants[key] = nil
        return nil
    }

    /// `abandoned` is checked once a second while the request waits: when it turns true (the
    /// client is gone), the dialog closes and nothing is approved. Every dialog's outcome is added to
    /// Recent Approvals as `note` describes it; a repeat inside the grace window asks nothing and adds nothing.
    /// A repeat that the user allowed in the app (`RepeatApprovals`) asks nothing either; the caller adds
    /// it once it has read the keys.
    func authorize(_ ask: ApprovalAsk, graceKey: String?, repeatable: RepeatApprovals.Candidate? = nil, note: ApprovalNote,
                   admission: UpdateAdmissionGate, permit: UpdateAdmissionGate.Request,
                   abandoned: (() -> Bool)? = nil) throws -> CLIApproval {
        var note = note
        /// Asked before waiting for another request's dialog, and again after.
        func repeated() -> CLIApproval? {
            guard let repeatable else { return nil }
            switch RepeatApprovals.shared.use(repeatable.scope) {
            case .allowed(let context, let id): return .repeated(context, id: id)
            case .changed(let variables):
                note.detail = "Asked again: a different value in " + variables.joined(separator: ", ")
                return nil
            case .notCovered: return nil
            }
        }
        if let approval = repeated() { return approval }
        promptLock.lock(); defer { promptLock.unlock() }
        if let graceKey, let approval = grant(for: graceKey) { return approval }
        if let approval = repeated() { return approval }
        // It may have waited for another dialog: don't open one for a client that is already gone.
        if let abandoned, abandoned() { throw WithdrawnError() }

        let link = PhoneLink.shared
        let race = ApprovalRace<CLIApproval>()
        let ctx = LAContext()
        var phone: PhoneAsk?
        defer { phone?.close() }
        var phoneTried = false, macStarted = false
        let dialog = DialogFlag()
        defer { dialog.end() }
        var reviewWindow: MapReviewWindow?
        defer { reviewWindow?.close() }
        var requestWindow: ApprovalWindow?
        defer { requestWindow?.close() }

        func askPhone() {
            guard !phoneTried, phone == nil else { return }
            phoneTried = true
            phone = link.ask(ask, race: race, admission: admission, parent: permit)
        }
        func touchID(phone: Bool) {
            dialog.begin()
            ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: Self.dialogText(ask.reason, phone: phone)) { ok, error in
                dialog.end()
                if ok {
                    race.approve(.mac(ctx), by: .mac)
                } else {
                    let error = error ?? LAError(.authenticationFailed)
                    if let e = error as? LAError, e.code == .userCancel || e.code == .authenticationFailed {
                        race.deny(error, by: .mac)
                    } else {
                        race.stepAside(.mac, because: error)
                    }
                }
            }
        }

        /// A no in one of Keynod's own windows. A locked screen only takes this Mac out: the iPhone may still answer.
        func macRefused(_ error: Error) {
            if error is ScreenLockedError { race.stepAside(.mac, because: error) } else { race.deny(error, by: .mac) }
        }

        func startMac() {
            macStarted = true
            let phoneAsked = phone != nil
            if let details = ask.details, ask.needsWindow || Prefs.alwaysShowsApprovalWindow {
                // The whole request in Keynod's own window, with Touch ID in it.
                dialog.begin()
                requestWindow = ApprovalWindow(details, phone: phoneAsked) { answer in
                    dialog.end()
                    switch answer {
                    case .approved(let context):
                        if race.isDecided { context.invalidate() }
                        race.approve(.mac(context), by: .mac)
                    case .denied(let error): macRefused(error)
                    }
                }
                return
            }
            guard let review = ask.review else { return touchID(phone: phoneAsked) }
            // Everything is listed in Keynod's own window first; Touch ID then confirms it.
            reviewWindow = MapReviewWindow(review) { refusal in
                // A no may also follow "Allow…", while Touch ID asks: it ends the request and with it that dialog.
                guard !race.isDecided else { return }
                if let refusal { macRefused(refusal) } else { touchID(phone: phoneAsked) }
            }
        }

        func remoteNow() -> Bool { link.isRemote && !ask.macOnly }

        if remoteNow() { askPhone() }
        if phone == nil { startMac() }

        var outcome: ApprovalRace<CLIApproval>.Outcome
        while true {
            if let decided = race.wait(timeout: 1) { outcome = decided; break }
            if let abandoned, abandoned() {
                race.deny(WithdrawnError(), by: .mac)
                continue
            }
            let remote = remoteNow()
            if remote, !phoneTried { askPhone() }
            if !remote, !macStarted { startMac() }
            if !macStarted, let reason = race.reason(.phone) {
                if (reason as? LinkError) == .expired { race.stepAside(.mac, because: reason) } else { startMac() }
            }
            if phone == nil, macStarted, let reason = race.reason(.mac) {
                race.stepAside(.phone, because: reason)
            }
        }
        phone?.close()

        switch outcome {
        case .approved(let approval, let side):
            if side == .phone { ctx.invalidate() }
            if let graceKey {
                lock.lock()
                grants[graceKey] = (approval, Date().addingTimeInterval(Self.grace), repeatable?.scope)
                lock.unlock()
            }
            let record = note.record(.approved, on: side == .phone ? .iPhone : .mac)
            // Before the entry is listed, so its button is there from the start.
            if let repeatable { RepeatApprovals.shared.remember(repeatable, id: record.id) }
            ApprovalHistory.shared.record(record)
            return approval
        case .failed(let error, let side):
            ctx.invalidate()
            let decision = Self.decision(for: error)
            ApprovalHistory.shared.record(note.record(decision, on: decision == .denied ? (side == .phone ? .iPhone : .mac) : nil))
            throw error
        }
    }

    /// Touch ID (or the Mac password, in the system's own dialog) for what the user is doing in a
    /// Keynod window. This Mac only, every time, and not listed in Recent Approvals: the caller does that.
    /// `abandoned` is checked once a second, also while another request's dialog is up.
    func confirmOnMac(_ reason: String, abandoned: () -> Bool) throws {
        while !promptLock.lock(before: Date().addingTimeInterval(1)) {
            if abandoned() { throw WithdrawnError() }
        }
        defer { promptLock.unlock() }
        if abandoned() { throw WithdrawnError() }
        let race = ApprovalRace<CLIApproval>()
        let context = LAContext()
        defer { context.invalidate() }
        VaultSession.setCLIAuthenticating(true)
        defer { VaultSession.setCLIAuthenticating(false) }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: Self.dialogText(reason, phone: false)) { ok, error in
            if ok { race.approve(.mac(context), by: .mac) } else { race.deny(error ?? LAError(.authenticationFailed), by: .mac) }
        }
        while true {
            switch race.wait(timeout: 1) {
            case .approved: return
            case .failed(let error, _): throw error
            case nil: if abandoned() { race.deny(WithdrawnError(), by: .mac) }
            }
        }
    }

    /// How a dialog that approved nothing is listed in Recent Approvals.
    static func decision(for error: Error) -> ApprovalRecord.Decision {
        ApprovalRecord.Decision(failure: error, withdrawn: error is WithdrawnError)
    }

    struct WithdrawnError: Error, CustomStringConvertible {
        var description: String { "withdrawn: the command stopped before it was approved" }
    }

    /// Keeps the menu bar popover open while this request's Touch ID dialog is up. A request that never
    /// showed one (answered on the iPhone, or in the review window) ends without touching the count.
    private final class DialogFlag {
        private let lock = NSLock()
        private var up = false
        private var over = false

        func begin() {
            lock.lock(); defer { lock.unlock() }
            guard !up, !over else { return }
            up = true
            VaultSession.setCLIAuthenticating(true)
        }

        func end() {
            lock.lock(); defer { lock.unlock() }
            over = true
            guard up else { return }
            up = false
            VaultSession.setCLIAuthenticating(false)
        }
    }

    private static func dialogText(_ reason: String, phone: Bool) -> String {
        // `ApprovalText.reasonLimit` leaves room for the label, so it never cuts the reason.
        let reason = DevMode.isOn ? DevMode.approvalLabel + reason : reason
        guard phone else { return reason }
        let hint = " \u{2014} or approve on your iPhone"
        return reason.count + hint.count <= 260 ? reason + hint : String(reason.prefix(260 - hint.count - 1)) + "\u{2026}" + hint
    }
}

// MARK: - Caller identification

struct CallerInfo {
    struct Entry {
        let pid: pid_t
        let start: UInt64?
        let path: String?
        let display: String
        let isClaude: Bool
        /// Keynod's own `keynod mcp` (real path and arguments from the kernel).
        let isMCPServer: Bool
    }

    static let incompleteMessage = "refused: the calling process can't be identified (it has exited, or its "
        + "arguments or working directory can't be read)"

    /// This app's own executable (real path): a parent running it as `keynod mcp` is named so.
    private static let ownExecutable = AppIdentity.realExecutablePath()

    let pid: pid_t
    let admissionPermit: UpdateAdmissionGate.Request
    /// From the kernel, for the verified pid.
    let argv: [String]
    let cwd: String?
    /// The client's parent (1 when it was detached and launchd adopted it), and when that parent started.
    let parentPID: pid_t?
    let parentStart: UInt64?
    let chain: [Entry]
    /// The parent walk didn't reach launchd (its limit, or a parent that couldn't be read), so
    /// Claude Code could be further up.
    let chainCut: Bool
    /// From the sealed request (`CLICaller`).
    let environment: String
    let variables: [String: String]?
    let exec: String?
    let execFound: String?
    let programIdentity: String?
    let target: String?
    let mapping: String?
    let mappingDigest: String?
    /// The verified process was still the same one after its details were read.
    let alive: Bool
    var fromClaude: Bool { chain.contains { $0.isClaude } }
    /// Claude Code, Keynod's own MCP server (any client: an agent sends what it runs) or something
    /// under it, or a chain too long to see to its end. Such a caller gets no repeat window, and
    /// `get` and `allow` are refused.
    var fromAgent: Bool { fromClaude || argv.dropFirst().first == "mcp" || chain.contains { $0.isMCPServer } || chainCut }
    /// Detached from its shell (launchd adopted it), e.g. `(keynod get … &)` from an agent's shell:
    /// nothing above it can be seen, so it is refused what an agent is refused.
    var detached: Bool { parentPID == 1 }

    /// Approvals and changes need all of it; without it they fail closed.
    var complete: Bool { alive && !argv.isEmpty && !(cwd ?? "").isEmpty }

    var repeatAnchor: String? {
        ApprovalText.repeatAnchor(parentPID: parentPID, parentStart: parentStart, chainCut: chainCut,
                                  chain: chain.map { (pid: $0.pid, start: $0.start, isClaude: $0.isClaude, isMCPServer: $0.isMCPServer) })
    }

    var graceAnchor: String? {
        if chainCut { return nil }
        return ApprovalText.graceAnchor(parentPID: parentPID, parentStart: parentStart,
                                        chain: chain.map { (pid: $0.pid, start: $0.start, isClaude: $0.isClaude || $0.isMCPServer) })
    }

    /// Built right after the request is opened, then the peer is checked to be
    /// the same process still, so these details can't belong to a successor.
    init(peer: PeerIdentity.Peer, claimed: CLICaller, admissionPermit: UpdateAdmissionGate.Request) {
        self.admissionPermit = admissionPermit
        pid = peer.pid
        argv = ProcInfo.argv(pid)
        cwd = ProcInfo.cwd(of: pid)
        parentPID = ProcInfo.parent(of: pid)
        parentStart = parentPID.flatMap { ProcInfo.startTime(of: $0) }
        var entries: [Entry] = []
        var current = parentPID
        while let p = current, p > 1, entries.count < 32 {
            let path = ProcInfo.path(of: p)
            let args = ProcInfo.argv(p)
            let name = path.map { URL(fileURLWithPath: $0).lastPathComponent }
                ?? args.first.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "?"
            let claude = ClaudeProcess.matches(name: name, path: path, argv: args)
            let mcp = ApprovalText.isOwnMCPServer(path: path, argv: args, ownExecutable: Self.ownExecutable)
            let display = claude ? "claude"
                : ApprovalText.parentName(name: name, path: path, argv: args, ownExecutable: Self.ownExecutable)
            entries.append(Entry(pid: p, start: ProcInfo.startTime(of: p), path: path, display: display,
                                 isClaude: claude, isMCPServer: mcp))
            current = ProcInfo.parent(of: p)
        }
        chain = entries
        chainCut = current != 1
        environment = claimed.environment
        variables = claimed.variables
        exec = claimed.exec
        execFound = claimed.execFound
        programIdentity = claimed.programIdentity
        target = claimed.target
        mapping = claimed.mapping
        mappingDigest = claimed.mappingDigest
        alive = PeerIdentity.isAlive(peer)
    }
}

enum ProcInfo {
    static func path(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let n = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return n > 0 ? String(cString: buffer) : nil
    }

    static func cwd(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
    }

    static func parent(of pid: pid_t) -> pid_t? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    static func realPath(_ path: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        guard realpath(path, &buffer) != nil else { return nil }
        return String(cString: buffer)
    }

    /// When the process started, in microseconds since 1970 (tells a recycled pid apart).
    static func startTime(of pid: pid_t) -> UInt64? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return UInt64(start.tv_sec) * 1_000_000 + UInt64(start.tv_usec)
    }

    static func argv(_ pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return [] }
        let argc = Int(buffer[0]) | Int(buffer[1]) << 8 | Int(buffer[2]) << 16 | Int(buffer[3]) << 24
        var i = 4
        while i < size, buffer[i] != 0 { i += 1 }
        while i < size, buffer[i] == 0 { i += 1 }
        var args: [String] = []
        while args.count < argc, i < size {
            let start = i
            while i < size, buffer[i] != 0 { i += 1 }
            args.append(String(decoding: buffer[start..<i], as: UTF8.self))
            i += 1
        }
        return args
    }
}
