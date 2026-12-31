import CloudKit
import LocalAuthentication
import SwiftUI
import UserNotifications

func phoneLog(_ message: String) { NSLog("Keynod: %@", message) }

extension String {
    var visibleText: String {
        String(unicodeScalars.compactMap { scalar -> Character? in
            switch scalar.value {
            case 0x09, 0x0A, 0x0D: return " "
            case 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: return nil
            default: return scalar.properties.generalCategory == .control ? nil : Character(scalar)
            }
        })
    }
}

extension PairedMac {
    /// This Mac's requests, remote mode, stay-awake state and commands.
    var cloud: LinkCloud { LinkCloud.shared.zone(zoneName) }
    /// This iPhone's keys for this Mac only.
    var keys: PhoneKeys { PhoneKeys(slot: slot) }
}

@MainActor
final class PhoneModel: ObservableObject {
    static let shared = PhoneModel()

    /// Names a request by the zone it is in as well: an id alone could be used again by another Mac.
    struct RequestKey: Hashable {
        let zone: String
        let id: UUID
    }

    struct PendingRequest: Identifiable, Equatable {
        let request: LinkRequest
        let payload: Data
        /// The Mac whose zone it is in and whose key signed it.
        let mac: PairedMac
        var images: [Data] = []
        var id: RequestKey { RequestKey(zone: mac.zoneName, id: request.id) }

        static func == (a: PendingRequest, b: PendingRequest) -> Bool {
            a.request == b.request && a.payload == b.payload && a.mac == b.mac && a.images.count == b.images.count
        }
    }

    /// What the iPhone knows about one Mac beyond its pairing.
    struct MacState {
        fileprivate(set) var mode: LinkMode?
        fileprivate(set) var modeChanging = false
        fileprivate(set) var awake: LinkAwake?
        fileprivate(set) var commandSending = false
        /// When this Mac's records were last read, to within `readStep`. Until they are, nobody knows whether it has
        /// said anything about staying awake.
        fileprivate(set) var readAt: Date?
        var isRead: Bool { readAt != nil }
        /// An old report is the Mac's silence, not this iPhone's: it can reach iCloud.
        func isReadNow(now: Date = Date()) -> Bool { readAt.map { now.timeIntervalSince($0) < 3 * Self.readStep } ?? false }
        /// Not every look, because each change draws the cards again.
        static let readStep: TimeInterval = 20
        fileprivate(set) var talk = LinkTalk()
        fileprivate var rejectedModeSignature: Data?
        fileprivate var rejectedAwakeSignature: Data?
    }


    private var imageCache: [RequestKey: [Data]] = [:]
    private var badImages: Set<RequestKey> = []

    enum PairingState: Equatable {
        case idle
        case starting
        case waitingForMac(code: String)
        case failed(String)
        case done
    }

    @Published private(set) var macs: [PairedMac] = []
    @Published private var states: [PairedMac.ID: MacState] = [:]
    @Published private(set) var requests: [PendingRequest] = []
    @Published private(set) var pairing: PairingState = .idle
    @Published private(set) var pairingMacName: String?
    @Published private(set) var notificationsAllowed = true
    @Published private(set) var busy: Set<RequestKey> = []
    @Published var banner: String?
    @Published private(set) var notificationProblem: String?
    @Published private(set) var syncProblem: String?
    @Published var focusedRequest: RequestKey?

    private static let requestsSubscription = "keynod-requests"
    private static let closedSubscription = "keynod-requests-closed"
    private static let schemaKey = "KeynodRequestSchemaCreated.v1"
    private static let refreshInterval: Duration = .seconds(3)

    private var pollTask: Task<Void, Never>?
    private var pairingTask: Task<Void, Never>?
    private var bannerTask: Task<Void, Never>?
    private var refreshRunning = false
    private var refreshAgain = false
    private var refreshWaiters: [CheckedContinuation<Void, Never>] = []
    private var refreshFailures = 0
    private var subscribing = false
    private var answered: Set<RequestKey> = []

    private init() { if let name = Self.tryState { pretend(name) } else { loadMacs() } }

    private func loadMacs() {
        macs = Self.storedMacs()
        for mac in macs {
            guard let saved = UserDefaults.standard.data(forKey: Self.talkKey(mac)),
                  let talk = try? LinkCoding.decode(LinkTalk.self, from: saved) else { continue }
            states[mac.id, default: MacState()].talk = talk
        }
    }

    private static func storedMacs() -> [PairedMac] {
        do {
            return try PhoneKeys.loadMacs()
        } catch {
            phoneLog("couldn't read the pairing from the keychain: \(error)")
            return []
        }
    }

    var hasSeveralMacs: Bool { macs.count > 1 }
    func state(of mac: PairedMac) -> MacState { states[mac.id] ?? MacState() }

    /// "your Mac" while there is only one.
    private func callName(_ mac: PairedMac) -> String { hasSeveralMacs ? mac.name.visibleText : "your Mac" }

    // MARK: Lifecycle

    func didBecomeActive() {
        if Self.tryState != nil { return }
        if macs.isEmpty, pairing == .idle { loadMacs() }
        startPolling()
        for mac in macs { talk(with: mac) { $0.see() } }
        guard !macs.isEmpty else { return }
        Task {
            await requestNotificationPermission()
            if notificationProblem != nil { await ensureSubscriptions() }
        }
    }

    func didResignActive() {
        pollTask?.cancel()
        pollTask = nil
    }

    private func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: Self.refreshInterval)
            }
        }
    }

    // MARK: Reading iCloud

    func refresh() async {
        if refreshRunning {
            refreshAgain = true
            await withCheckedContinuation { refreshWaiters.append($0) }
            return
        }
        refreshRunning = true
        repeat {
            refreshAgain = false
            await Task { await self.readRequests() }.value
        } while refreshAgain
        refreshRunning = false
        let waiters = refreshWaiters
        refreshWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    private func readRequests() async {
        let macs = self.macs
        guard !macs.isEmpty else {
            if !requests.isEmpty { requests = [] }
            return
        }
        let startedAt = Date()
        var zones: [(mac: PairedMac, records: [CKRecord])] = []
        // Zones that couldn't be read now. What is known about them stays; the other Macs go on.
        var unread: Set<String> = []
        var failure: Error?
        for mac in macs {
            do {
                zones.append((mac, try await Self.readZone(mac.cloud)))
            } catch {
                unread.insert(mac.zoneName)
                failure = failure ?? error
            }
        }
        guard self.macs == macs else { return }
        if let failure {
            noteReadFailure(failure)
            guard !zones.isEmpty else { return }
        } else {
            refreshFailures = 0
            if syncProblem != nil { syncProblem = nil } // Each change draws everything again.
        }

        var open = requests.filter { unread.contains($0.id.zone) && $0.request.expires > startedAt }
        var present: Set<RequestKey> = []
        for (mac, records) in zones {
            adoptMode(from: records, mac: mac)
            adoptAwake(from: records, mac: mac)
            let awake = state(of: mac).awake
            talk(with: mac) { $0.giveUp(awake, seen: seenNow) }
            await readRequests(in: records, of: mac, open: &open, present: &present)
        }
        let isKept = { (key: RequestKey) in present.contains(key) || unread.contains(key.zone) }
        answered = answered.filter(isKept)
        imageCache = imageCache.filter { isKept($0.key) }
        badImages = badImages.filter(isKept)
        guard self.macs == macs else { return }
        open.removeAll { answered.contains($0.id) }
        open.sort { ($0.request.created, $0.request.id.uuidString) > ($1.request.created, $1.request.id.uuidString) }
        if open != requests { requests = open }
        await removeStaleNotifications(open: Set(open.map(\.id)), unread: unread, deliveredBefore: startedAt)
    }

    /// One Mac's open requests. Only that Mac's key counts for what is in its zone.
    private func readRequests(in records: [CKRecord], of mac: PairedMac, open: inout [PendingRequest],
                              present: inout Set<RequestKey>) async {
        let now = Date()
        let responses = Set(records.filter { $0.recordType == Link.RecordType.response }.map(\.recordID.recordName))
        for record in records where record.recordType == Link.RecordType.request {
            let name = record.recordID.recordName
            guard let id = Link.requestID(fromName: name) else { continue }
            let key = RequestKey(zone: mac.zoneName, id: id)
            present.insert(key)
            guard !answered.contains(key),
                  !responses.contains(Link.responseName(id)),
                  let payload = record.data(Link.Field.payload),
                  let signature = record.data(Link.Field.signature),
                  !badImages.contains(key) else { continue }
            let request: LinkRequest
            var images: [Data] = []
            do {
                request = try LinkFlow.checkRequest(payload: payload, signature: signature, mac: mac, now: now,
                                                    images: imageCache[key])
                images = imageCache[key] ?? []
            } catch LinkError.missingImages {
                guard let fetched = await Self.loadImages(name, from: mac.cloud) else { continue }
                do {
                    request = try LinkFlow.checkRequest(payload: payload, signature: signature, mac: mac, now: now,
                                                        images: fetched)
                } catch {
                    badImages.insert(key)
                    phoneLog("dropped a request whose pictures didn't verify")
                    continue
                }
                imageCache[key] = fetched
                images = fetched
            } catch {
                continue
            }
            guard request.id == id else { continue }
            open.append(PendingRequest(request: request, payload: payload, mac: mac, images: images))
        }
    }

    private static func loadImages(_ recordName: String, from cloud: LinkCloud) async -> [Data]? {
        guard let record = try? await cloud.fetch(recordName) else { return nil }
        var images: [Data] = []
        for n in 0..<Link.maxImages {
            guard let url = (record[Link.Field.image(n)] as? CKAsset)?.fileURL else { break }
            guard let data = try? Data(contentsOf: url) else { return nil }
            images.append(data)
        }
        return images
    }

    private static func readZone(_ cloud: LinkCloud) async throws -> [CKRecord] {
        guard let db = cloud.database else {
            throw LinkError.malformed("iCloud isn't configured in this build.")
        }
        var records: [CKRecord] = []
        var token: CKServerChangeToken?
        do {
            while true {
                let changes = try await db.recordZoneChanges(
                    inZoneWith: cloud.zoneID, since: token, desiredKeys: [Link.Field.payload, Link.Field.signature])
                for result in changes.modificationResultsByID.values {
                    if case .success(let modification) = result { records.append(modification.record) }
                }
                token = changes.changeToken
                if !changes.moreComing { return records }
            }
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
            return []
        }
    }

    private func adoptMode(from records: [CKRecord], mac: PairedMac) {
        guard let record = records.first(where: { $0.recordType == Link.RecordType.mode }),
              let payload = record.data(Link.Field.payload),
              let signature = record.data(Link.Field.signature) else { return }
        var keys = [mac.macKey]
        if let own = try? mac.keys.denyKey().signingPublicKey.x963Representation { keys.append(own) }
        var known = state(of: mac)
        do {
            let incoming = try LinkFlow.checkMode(payload: payload, signature: signature, keys: keys)
            if let current = known.mode, incoming.at <= current.at { return }
            known.rejectedModeSignature = nil
            known.mode = incoming
            states[mac.id] = known
        } catch {
            if known.rejectedModeSignature != signature {
                known.rejectedModeSignature = signature
                states[mac.id] = known
                phoneLog("ignored a remote mode record that didn't verify: \(error)")
            }
        }
    }

    private func adoptAwake(from records: [CKRecord], mac: PairedMac) {
        if Date().timeIntervalSince(state(of: mac).readAt ?? .distantPast) > MacState.readStep {
            states[mac.id, default: MacState()].readAt = Date()
        }
        guard let record = records.first(where: { $0.recordType == Link.RecordType.awake }),
              let payload = record.data(Link.Field.payload),
              let signature = record.data(Link.Field.signature) else { return }
        var known = state(of: mac)
        do {
            let incoming = try LinkFlow.checkAwake(payload: payload, signature: signature, macKey: mac.macKey)
            guard incoming.replaces(known.awake) else { return }
            known.rejectedAwakeSignature = nil
            let last = known.awake
            known.awake = incoming
            states[mac.id] = known
            talk(with: mac) { $0.hear(incoming, after: last, seen: seenNow) }
        } catch {
            if known.rejectedAwakeSignature != signature {
                known.rejectedAwakeSignature = signature
                states[mac.id] = known
                phoneLog("ignored a stay-awake record that didn't verify: \(error)")
            }
        }
    }

    /// Now, while the app is on the screen.
    private var seenNow: Date? { pollTask == nil ? nil : Date() }

    private static func talkKey(_ mac: PairedMac) -> String { "talk-" + Link.zoneName(forMac: mac.macKey) }

    private func talk(with mac: PairedMac, _ change: (inout LinkTalk) -> Void) {
        let last = state(of: mac).talk
        var talk = last
        change(&talk)
        guard talk != last else { return }
        states[mac.id, default: MacState()].talk = talk
        UserDefaults.standard.set(try? LinkCoding.encode(talk), forKey: Self.talkKey(mac))
    }

    private func noteReadFailure(_ error: Error) {
        if error is CancellationError { return }
        refreshFailures += 1
        if refreshFailures == 1 { phoneLog("couldn't read iCloud: \(error.localizedDescription)") }
        if refreshFailures >= 2 { syncProblem = Self.describe(error) }
    }

    private func removeStaleNotifications(open: Set<RequestKey>, unread: Set<String>, deliveredBefore cutoff: Date) async {
        let center = UNUserNotificationCenter.current()
        let stale = await center.deliveredNotifications().compactMap { note -> String? in
            guard note.date < cutoff,
                  let id = Self.requestKey(from: note.request.content.userInfo),
                  !open.contains(id), !unread.contains(id.zone) else { return nil }
            return note.request.identifier
        }
        if !stale.isEmpty { center.removeDeliveredNotifications(withIdentifiers: stale) }
    }

    private func removeNotifications(where matches: @escaping (RequestKey) -> Bool) {
        Task {
            let center = UNUserNotificationCenter.current()
            let matching = await center.deliveredNotifications().compactMap { note -> String? in
                guard let id = Self.requestKey(from: note.request.content.userInfo), matches(id) else { return nil }
                return note.request.identifier
            }
            if !matching.isEmpty { center.removeDeliveredNotifications(withIdentifiers: matching) }
        }
    }

    nonisolated static func requestKey(from userInfo: [AnyHashable: Any]) -> RequestKey? {
        guard let note = CKNotification(fromRemoteNotificationDictionary: userInfo) as? CKQueryNotification,
              let record = note.recordID, let id = Link.requestID(fromName: record.recordName) else { return nil }
        return RequestKey(zone: record.zoneID.zoneName, id: id)
    }

    // MARK: Approving, denying, and answering

    /// `fromNotification`: only the notification was on screen, not the card.
    func approve(_ id: RequestKey, fromNotification: Bool = false) async {
        await respond(id, .approve, fromNotification: fromNotification)
    }
    func deny(_ id: RequestKey) async { await respond(id, .deny) }

    func answer(_ id: RequestKey, choice: String?, text: String?) async {
        let words = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = (words?.isEmpty ?? true) ? nil : words
        guard choice != nil || text != nil else { return }
        await respond(id, .answer(choice: choice, text: text))
    }

    func startsFaceID(for id: RequestKey) -> Bool {
        requests.first { $0.id == id }?.request.needsFaceID ?? true
    }

    private enum Reply {
        case approve
        case deny
        case answer(choice: String?, text: String?)
    }

    private struct Verified {
        let request: LinkRequest
        let payload: Data
        let mac: PairedMac
    }

    private enum AnswerError: Error {
        case notOpen, alreadyAnswered, changed, notActive
    }

    private func respond(_ id: RequestKey, _ reply: Reply, fromNotification: Bool = false) async {
        guard let mac = macs.first(where: { $0.zoneName == id.zone }), !busy.contains(id) else { return }
        busy.insert(id)
        defer { busy.remove(id) }
        do {
            if case .approve = reply, !(await waitUntilActive()) { throw AnswerError.notActive }
            let open = try await fetchOpen(id, mac: mac)
            if let shown = requests.first(where: { $0.id == id }), shown.payload != open.payload {
                throw AnswerError.changed
            }
            let signed: (payload: Data, signature: Data)
            switch reply {
            case .approve:
                guard open.request.needsFaceID else { focus(id); return }
                if fromNotification, open.request.isCardOnly {
                    focus(id)
                    show("Read the whole request, then approve it here")
                    return
                }
                signed = try await approval(for: open)
            case .deny:
                signed = try signedWithDenyKey(for: mac) { try LinkFlow.deny(open.request, payload: open.payload, denyKey: $0) }
            case .answer(let choice, let text):
                if let choice, let options = open.request.options, !options.contains(choice) {
                    throw LinkError.malformed("That answer isn't one of the options.")
                }
                signed = try signedWithDenyKey(for: mac) {
                    try LinkFlow.answer(open.request, payload: open.payload, choice: choice, text: text, signer: $0)
                }
            }
            let cloud = mac.cloud
            let record = cloud.newRecord(Link.RecordType.response, Link.responseName(id.id))
            record[Link.Field.payload] = signed.payload
            record[Link.Field.signature] = signed.signature
            try await cloud.create(record)
            retire(id, answered: true)
            if case .deny = reply {} else { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            show(doneText(reply, for: open))
        } catch {
            fail(error, id: id, reply: reply)
        }
    }

    private func fetchOpen(_ id: RequestKey, mac: PairedMac) async throws -> Verified {
        let cloud = mac.cloud
        async let requestRecord = cloud.fetch(Link.requestName(id.id))
        async let responseRecord = cloud.fetch(Link.responseName(id.id))
        guard let record = try await requestRecord else { throw AnswerError.notOpen }
        if try await responseRecord != nil { throw AnswerError.alreadyAnswered }
        guard let payload = record.data(Link.Field.payload), let signature = record.data(Link.Field.signature) else {
            throw LinkError.malformed("The request is incomplete.")
        }
        let request = try LinkFlow.checkRequest(payload: payload, signature: signature, mac: mac, images: imageCache[id])
        guard request.id == id.id else { throw LinkError.wrongRequest }
        return Verified(request: request, payload: payload, mac: mac)
    }

    private func approval(for open: Verified) async throws -> (payload: Data, signature: Data) {
        let command = String(open.request.command.visibleText.prefix(120))
        let reason: String
        if open.request.kind == "permission" {
            let tool = command.hasPrefix("Permission: ") ? String(command.dropFirst("Permission: ".count)) : command
            let agent = open.request.agentName.visibleText
            reason = tool.isEmpty ? "Allow \(agent) tool" : "Allow \(agent): \(tool)"
        } else {
            reason = command.isEmpty ? "Approve this request" : "Approve \(command)"
        }
        // The notification's Approve button leads straight here, so with several Macs this names the one.
        let asking = hasSeveralMacs ? "\(PairedMacs.short(open.mac.name.visibleText)): \(reason)" : reason
        let context = LAContext()
        context.localizedFallbackTitle = ""
        defer { context.invalidate() }
        _ = try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: asking)
        guard Date() < open.request.expires else { throw LinkError.expired }
        let request = open.request
        let payload = open.payload
        let keys = open.mac.keys
        return try await Task.detached {
            let fieldKey: LinkAgreer
            let approveKey: LinkSigner
            do {
                fieldKey = try keys.fieldKey(context: context)
                approveKey = try keys.approveKey(context: context)
            } catch let error as PhoneKeys.Failure {
                throw error
            } catch {
                throw PhoneKeys.Failure.unusableKeys
            }
            do {
                return try LinkFlow.approve(request, payload: payload, fieldKey: fieldKey, approveKey: approveKey)
            } catch let error as LinkError {
                throw error
            } catch {
                throw PhoneKeys.Failure.unusableKeys
            }
        }.value
    }

    private func signedWithDenyKey(
        for mac: PairedMac, _ make: (LinkSigner) throws -> (payload: Data, signature: Data)
    ) throws -> (payload: Data, signature: Data) {
        do {
            return try make(try mac.keys.denyKey())
        } catch let error as PhoneKeys.Failure {
            throw error
        } catch let error as LinkError {
            throw error
        } catch {
            throw PhoneKeys.Failure.unusableKeys
        }
    }

    private func doneText(_ reply: Reply, for open: Verified) -> String {
        let request = open.request
        switch reply {
        case .approve:
            return request.kind == "permission" ? "Allowed — \(request.agentName.visibleText) continues" : "Approved — \(callName(open.mac)) continues"
        case .deny:
            return request.kind == "reply" ? "Session stopped" : "Denied"
        case .answer(let choice, _):
            if request.kind == "reply" {
                return choice == "Stop" ? "Sent — session stopping" : "Sent — session continuing"
            }
            return "Sent"
        }
    }

    private func fail(_ error: Error, id: RequestKey, reply: Reply) {
        switch error {
        case AnswerError.notOpen:
            retire(id, answered: false)
            show("This request is no longer open")
        case AnswerError.alreadyAnswered:
            retire(id, answered: true)
            show("Already answered")
        case let error as CKError where error.code == .serverRecordChanged:
            retire(id, answered: true)
            show("Already answered")
        case AnswerError.changed:
            show("This request changed. Review it again.")
            Task { await refresh() }
        case AnswerError.notActive:
            show("Open Keynod to approve")
        case let error as LAError where [.userCancel, .systemCancel, .appCancel].contains(error.code):
            break
        case LinkError.expired:
            retire(id, answered: false)
            show("This request has expired")
        default:
            let verb: String
            switch reply {
            case .approve: verb = "approve"
            case .deny: verb = "deny"
            case .answer: verb = "answer"
            }
            phoneLog("couldn't \(verb) a request: \(error)")
            show("Couldn't \(verb): \(Self.describe(error))")
        }
    }

    private func retire(_ id: RequestKey, answered wasAnswered: Bool) {
        if wasAnswered { answered.insert(id) }
        requests.removeAll { $0.id == id }
        removeNotifications { $0 == id }
    }

    private func waitUntilActive(timeout: TimeInterval = 10) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while UIApplication.shared.applicationState != .active {
            guard Date() < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }

    func show(_ text: String) {
        banner = text
        bannerTask?.cancel()
        bannerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.banner = nil
        }
    }

    func focus(_ id: RequestKey) { focusedRequest = id }

    // MARK: Remote mode

    func setRemote(_ on: Bool, for mac: PairedMac) async {
        guard macs.contains(mac), !state(of: mac).modeChanging else { return }
        let previous = state(of: mac).mode
        var applied: LinkMode?
        states[mac.id, default: MacState()].modeChanging = true
        defer { states[mac.id]?.modeChanging = false }
        do {
            let key = try mac.keys.denyKey()
            let signed = try LinkFlow.makeMode(remote: on, by: "phone", signer: key)
            let change = try LinkFlow.checkMode(payload: signed.payload, signature: signed.signature,
                                                keys: [key.signingPublicKey.x963Representation])
            applied = change
            states[mac.id]?.mode = change
            let cloud = mac.cloud
            let record = cloud.newRecord(Link.RecordType.mode, Link.modeName)
            record[Link.Field.payload] = signed.payload
            record[Link.Field.signature] = signed.signature
            try await cloud.put(record)
            guard macs.contains(mac) else { return }
            show(on ? "Remote mode on — \(callName(mac)) will ask here" : "Remote mode off — \(callName(mac)) will use Touch ID")
        } catch {
            phoneLog("couldn't change remote mode: \(error)")
            if let applied, states[mac.id]?.mode == applied { states[mac.id]?.mode = previous }
            show("Couldn't change remote mode: \(Self.describe(error))")
        }
    }

    // MARK: Mac commands

    /// `until` and `battery` are for "awake-set", which only a Mac that answers knows.
    func sendCommand(_ action: String, until: Date? = nil, battery: Bool? = nil, to mac: PairedMac) async {
        guard macs.contains(mac), !state(of: mac).commandSending else { return }
        states[mac.id, default: MacState()].commandSending = true
        defer { states[mac.id]?.commandSending = false }
        let asked = LinkAsked(id: UUID(), action: action, at: Self.nextCommandTime())
        let answers = state(of: mac).awake?.answersCommands == true
        if answers { talk(with: mac) { $0.ask(asked) } }
        do {
            let signed = try signedWithDenyKey(for: mac) { signer in
                let made = try LinkFlow.makeCommand(action: action, id: asked.id, now: asked.at, until: until, battery: battery, signer: signer)
                return (made.payload, made.signature)
            }
            let cloud = mac.cloud
            let record = cloud.newRecord(Link.RecordType.command, Link.commandName(asked.id))
            record[Link.Field.payload] = signed.payload
            record[Link.Field.signature] = signed.signature
            do { try await cloud.create(record) } catch let error as CKError where answers && Self.maySave(error) {
                // The card waits for the Mac, which knows.
                phoneLog("iCloud didn't say whether it has the command: \(error)")
            }
            // In iCloud is all it is so far: the Mac may be asleep, on battery or not set up.
            let name = callName(mac)
            switch action {
            case "lock": show("Asked \(name) to lock")
            case "sleep": show("Asked \(name) to sleep")
            case "awake-on": show("Asked \(name) to stay awake. It\u{2019}s on when the button shows a time.")
            case _ where answers: break // The card says that it waits.
            case "awake-off": show("Asked \(name) to stop staying awake")
            default: show("Command sent")
            }
        } catch {
            phoneLog("couldn't send command to Mac: \(error)")
            let why = Self.describe(error)
            // On the card it stays, for someone who has put the iPhone away already.
            if answers { talk(with: mac) { $0.notSent(asked, why: why, seen: seenNow) } } else { show("Couldn't send command: \(why)") }
        }
    }

    /// The connection was lost on the way, so iCloud may have it all the same. Or it has it already.
    private static func maySave(_ error: CKError) -> Bool {
        [.networkFailure, .serverResponseLost, .serverRecordChanged].contains(error.code)
    }

    /// Saved, so that it also comes after the last one before a restart.
    private static func nextCommandTime() -> Date {
        let key = "lastCommandAt"
        let next = LinkCommand.time(after: UserDefaults.standard.object(forKey: key) as? Date)
        UserDefaults.standard.set(next, forKey: key)
        return next
    }

    // MARK: Pairing

    private enum PairingFailure: Error { case declined, timedOut }

    func pair(qrText: String) {
        guard pairingTask == nil else { return }
        pairingTask = Task { [weak self] in
            await self?.runPairing(qrText: qrText)
            self?.pairingTask = nil
        }
    }

    func cancelPairing() { pairingTask?.cancel() }

    func resetPairing() {
        guard pairingTask == nil else { return }
        pairing = .idle
        pairingMacName = nil
    }

    private func runPairing(qrText: String) async {
        pairing = .starting
        pairingMacName = nil
        var offer: PairOffer?
        var keys: PhoneKeys?
        defer { UIApplication.shared.isIdleTimerDisabled = false }
        do {
            let parsed: PairOffer
            do {
                parsed = try PairOffer(qrText: qrText)
            } catch {
                throw Message("That isn't a Keynod pairing code. On your Mac open Keynod Settings → Pair iPhone….")
            }
            offer = parsed
            guard parsed.expires > Date() else {
                throw Message("This pairing code has expired. Show a new one on your Mac.")
            }
            guard parsed.expires.timeIntervalSinceNow <= Link.pairingTTL + Link.clockSkew else {
                throw Message("This pairing code isn't valid.")
            }
            if let problem = Self.biometryProblem() { throw Message(problem) }
            if let problem = await Self.iCloudProblem() { throw Message(problem) }
            if let problem = PairedMacs.problem(adding: parsed, to: try PhoneKeys.loadMacs()) { throw Message(problem) }
            pairingMacName = parsed.macName

            // Not the code's own id: the same code scanned again must not touch a working pairing's keys.
            let slot = UUID().uuidString
            let created = PhoneKeys(slot: slot)
            keys = created
            let publicKeys = try created.createKeys()
            let reply = try LinkFlow.makePairReply(parsed, phoneName: UIDevice.current.name, approveKey: publicKeys.approve,
                                                   fieldKey: publicKeys.field, denyKey: publicKeys.deny)
            let cloud = LinkCloud.shared
            try await cloud.ensureZone()
            await cloud.delete([Link.pairingName(parsed.id)])
            let record = cloud.newRecord(Link.RecordType.pairing, Link.pairingName(parsed.id))
            record[Link.Field.payload] = reply.payload
            record[Link.Field.mac] = reply.mac
            try await cloud.create(record)

            pairing = .waitingForMac(code: reply.code)
            UIApplication.shared.isIdleTimerDisabled = true
            let ack = try await waitForAck(parsed, sentReply: reply.payload)
            UIApplication.shared.isIdleTimerDisabled = false
            guard ack.accepted else { throw PairingFailure.declined }

            // From the keychain again: the list may have changed while the Mac was asked.
            let stored = try PhoneKeys.loadMacs()
            let mac = PairedMac(name: PairedMacs.name(for: parsed, among: stored), macKey: parsed.macKey, pairedAt: Date(),
                                ownZone: parsed.ownZone, slot: slot)
            let (next, replaced) = PairedMacs.adding(mac, to: stored)
            try PhoneKeys.saveMacs(next)
            keys = nil
            await cloud.delete([Link.pairingName(parsed.id), Link.pairingAckName(parsed.id)])
            macs = next
            if let replaced { await forget(replaced) }
            pairing = .done
            if hasSeveralMacs { show("Paired with \(mac.name.visibleText)") }
            // On its own: `.done` closes the pairing sheet, which cancels this task.
            Task { await self.finishSetup() }
        } catch {
            if let offer { await LinkCloud.shared.delete([Link.pairingName(offer.id), Link.pairingAckName(offer.id)]) }
            // Only this attempt's keys: the Macs already paired keep theirs.
            keys?.deleteKeys()
            if error is CancellationError || Task.isCancelled {
                pairing = .idle
                pairingMacName = nil
            } else {
                phoneLog("pairing failed: \(error)")
                pairing = .failed(Self.pairingText(error))
            }
        }
    }

    private func waitForAck(_ offer: PairOffer, sentReply: Data) async throws -> PairAck {
        var failures = 0
        while Date() < offer.expires {
            try Task.checkCancellation()
            do {
                if let record = try await LinkCloud.shared.fetch(Link.pairingAckName(offer.id)) {
                    guard let payload = record.data(Link.Field.payload),
                          let signature = record.data(Link.Field.signature) else {
                        throw LinkError.malformed("The Mac's answer is incomplete.")
                    }
                    return try LinkFlow.checkPairAck(payload: payload, signature: signature, offer: offer, sentReply: sentReply)
                }
                failures = 0
            } catch let error as LinkError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failures += 1
                if failures >= 15 { throw error }
            }
            try await Task.sleep(for: .seconds(Link.pollInterval))
        }
        throw PairingFailure.timedOut
    }

    private func finishSetup() async {
        UIApplication.shared.registerForRemoteNotifications()
        async let subscribed: Void = ensureSubscriptions()
        await requestNotificationPermission()
        await subscribed
    }

    private static func iCloudProblem() async -> String? {
        guard let container = LinkCloud.shared.container else {
            return "iCloud isn't configured in this build."
        }
        switch try? await container.accountStatus() {
        case .available: return nil
        case .noAccount: return "Sign in to iCloud in Settings to pair with your Mac."
        case .restricted: return "iCloud is restricted on this iPhone."
        default: return "iCloud isn't available right now. Try again in a moment."
        }
    }

    private static func pairingText(_ error: Error) -> String {
        switch error {
        case PairingFailure.declined:
            return "Your Mac didn't accept the pairing. Try again from Keynod Settings."
        case PairingFailure.timedOut:
            return "Pairing timed out. Show a new code on your Mac and try again."
        case LinkError.badSignature:
            return "The answer from your Mac couldn't be verified. Try again with a new code."
        default:
            return describe(error)
        }
    }

    private static func biometryProblem() -> String? {
        let context = LAContext()
        var error: NSError?
        guard !context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else { return nil }
        let name = biometryName
        switch (error as? LAError)?.code {
        case .passcodeNotSet:
            return "Set a passcode and \(name) in Settings first. Keynod needs them to approve requests."
        case .biometryNotEnrolled:
            #if targetEnvironment(simulator)
            return "\(name) isn't set up. In the Simulator choose Features → Face ID → Enrolled."
            #else
            return "Set up \(name) in Settings first. Keynod needs it to approve requests."
            #endif
        case .biometryLockout:
            return "\(name) is locked. Unlock your iPhone with its passcode, then try again."
        default:
            return "\(name) isn't available on this iPhone."
        }
    }

    nonisolated static var biometryName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "Face ID"
        }
    }

    // MARK: Notifications

    func requestNotificationPermission() async {
        let center = UNUserNotificationCenter.current()
        if await center.notificationSettings().authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
        await refreshNotificationStatus()
    }

    func refreshNotificationStatus() async {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .denied: notificationsAllowed = false
        default: notificationsAllowed = true
        }
    }

    func ensureSubscriptions() async {
        if Self.tryState != nil { return }
        guard !macs.isEmpty, !subscribing else { return }
        subscribing = true
        defer { subscribing = false }
        do {
            try await Self.createSchemaIfNeeded()
            var failure: Error?
            for mac in macs {
                do { try await Self.installSubscriptions(for: mac) } catch { failure = failure ?? error }
            }
            if let failure { throw failure }
            notificationProblem = nil
        } catch {
            phoneLog("couldn't set up notifications: \(error)")
            UserDefaults.standard.removeObject(forKey: Self.schemaKey)
            notificationProblem = "Couldn't set up notifications: \(Self.describe(error))"
        }
    }

    private static func createSchemaIfNeeded() async throws {
        guard let db = LinkCloud.shared.database, !UserDefaults.standard.bool(forKey: schemaKey) else { return }
        try await LinkCloud.shared.ensureZone()
        let existing = try await db.allSubscriptions()
        if !existing.contains(where: { $0.subscriptionID.hasPrefix(requestsSubscription) }) {
            try await createRequestSchema()
        }
        UserDefaults.standard.set(true, forKey: schemaKey)
    }

    /// Each zone has its own pair. The first zone's keep the names older versions gave them.
    private static func subscriptions(for mac: PairedMac) -> (created: String, closed: String) {
        let suffix = mac.zoneName == Link.zoneName ? "" : "-" + mac.zoneName
        return (requestsSubscription + suffix, closedSubscription + suffix)
    }

    private static func installSubscriptions(for mac: PairedMac) async throws {
        let cloud = mac.cloud
        guard let db = cloud.database else { return }
        try await cloud.ensureZone()
        let ids = subscriptions(for: mac)

        let created = CKQuerySubscription(recordType: Link.RecordType.request, predicate: NSPredicate(value: true),
                                          subscriptionID: ids.created, options: [.firesOnRecordCreation])
        created.zoneID = cloud.zoneID
        let alert = CKSubscription.NotificationInfo()
        alert.titleLocalizationKey = "KEYNOD_TITLE"
        alert.titleLocalizationArgs = [Link.Field.title]
        alert.subtitleLocalizationKey = "KEYNOD_SUBTITLE"
        alert.subtitleLocalizationArgs = [Link.Field.subtitle]
        alert.alertLocalizationKey = "KEYNOD_BODY"
        alert.alertLocalizationArgs = [Link.Field.body]
        alert.soundName = "default"
        alert.category = KeynodNotification.category
        created.notificationInfo = alert

        let closed = CKQuerySubscription(recordType: Link.RecordType.request, predicate: NSPredicate(value: true),
                                         subscriptionID: ids.closed, options: [.firesOnRecordDeletion])
        closed.zoneID = cloud.zoneID
        let silent = CKSubscription.NotificationInfo()
        silent.shouldSendContentAvailable = true
        closed.notificationInfo = silent

        let result = try await db.modifySubscriptions(saving: [created, closed], deleting: [])
        for outcome in result.saveResults.values {
            if case .failure(let error) = outcome { throw error }
        }
    }

    private static func createRequestSchema() async throws {
        let cloud = LinkCloud.shared
        let name = "req-schema"
        let record = cloud.newRecord(Link.RecordType.request, name)
        record[Link.Field.payload] = Data([0])
        record[Link.Field.signature] = Data([0])
        record[Link.Field.title] = ""
        record[Link.Field.subtitle] = ""
        record[Link.Field.body] = ""
        record[Link.Field.expires] = Date()
        let blank = FileManager.default.temporaryDirectory.appendingPathComponent("keynod-schema-\(UUID().uuidString).jpg")
        if (try? Data([0]).write(to: blank)) != nil {
            for n in 0..<Link.maxImages { record[Link.Field.image(n)] = CKAsset(fileURL: blank) }
        }
        defer { try? FileManager.default.removeItem(at: blank) }
        do {
            try await cloud.create(record)
        } catch let error as CKError where error.code == .serverRecordChanged {
        }
        await cloud.delete([name])
    }

    // MARK: Unpairing

    func unpair(_ mac: PairedMac) async {
        let left = macs.filter { $0.id != mac.id }
        do {
            try PhoneKeys.saveMacs(left)
        } catch {
            phoneLog("couldn't save the paired Macs: \(error)")
            show("Couldn't unpair: \(Self.describe(error))")
            return
        }
        macs = left
        if left.isEmpty {
            pairingTask?.cancel()
            pairing = .idle
            pairingMacName = nil
            notificationProblem = nil
            syncProblem = nil
            focusedRequest = nil
            UNUserNotificationCenter.current().removeAllDeliveredNotifications()
            UIApplication.shared.unregisterForRemoteNotifications()
        }
        await forget(mac)
    }

    /// Drops what belonged to a pairing that is gone from the list: its keys, state and requests, and
    /// its notifications unless another pairing uses the same zone.
    private func forget(_ mac: PairedMac) async {
        mac.keys.deleteKeys()
        states[mac.id] = nil
        UserDefaults.standard.removeObject(forKey: Self.talkKey(mac))
        requests.removeAll { $0.mac.slot == mac.slot && $0.mac.id == mac.id }
        guard !macs.contains(where: { $0.zoneName == mac.zoneName }) else { return }
        busy = busy.filter { $0.zone != mac.zoneName }
        answered = answered.filter { $0.zone != mac.zoneName }
        let zone = mac.zoneName
        removeNotifications { $0.zone == zone }
        let ids = Self.subscriptions(for: mac)
        _ = try? await LinkCloud.shared.database?.modifySubscriptions(saving: [], deleting: [ids.created, ids.closed])
    }

    // MARK: Messages

    private struct Message: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    nonisolated static func describe(_ error: Error) -> String {
        switch error {
        case let error as Message:
            return error.description
        case let error as PhoneKeys.Failure:
            return error.description
        case let error as LinkError:
            switch error {
            case .expired: return "This request has expired."
            case .badSignature: return "The signature doesn't match your paired Mac."
            case .wrongVersion: return "Keynod on this iPhone and on your Mac are different versions. Update both."
            default: return error.description
            }
        case let error as LAError:
            let name = biometryName
            switch error.code {
            case .biometryNotEnrolled: return "\(name) isn't set up on this iPhone."
            case .biometryLockout: return "\(name) is locked. Unlock your iPhone with its passcode, then try again."
            case .biometryNotAvailable: return "\(name) isn't available right now."
            case .authenticationFailed: return "\(name) didn't recognize you."
            case .passcodeNotSet: return "Set a passcode on this iPhone first."
            default: return error.localizedDescription
            }
        case let error as CKError:
            switch error.code {
            case .notAuthenticated: return "Sign in to iCloud in Settings to use Keynod."
            case .networkUnavailable, .networkFailure: return "Can't reach iCloud. Check your connection."
            case .quotaExceeded: return "Your iCloud storage is full."
            case .requestRateLimited, .zoneBusy, .serviceUnavailable: return "iCloud is busy. Try again in a moment."
            case .permissionFailure: return "Keynod isn't allowed to use iCloud. Check Settings → iCloud."
            default: return error.localizedDescription
            }
        default:
            return error.localizedDescription
        }
    }
}

/// Only on the temporary branch: what the card looks like. Started with `-tryState <name>`.
extension PhoneModel {
    static var tryState: String? { UserDefaults.standard.string(forKey: "tryState") }

    func pretend(_ name: String) {
        let now = Date()
        func mac(_ name: String, _ byte: UInt8) -> PairedMac { PairedMac(name: name, macKey: Data(repeating: byte, count: 65), pairedAt: now, ownZone: true, slot: name) }
        let first = mac("MacBook Pro", 1), second = mac("Mac mini", 2)
        notificationsAllowed = true
        macs = name == "two" ? [first, second] : [first]
        func end(_ hours: Double) -> Date { now.addingTimeInterval(hours * 3600) }
        var state = MacState()
        state.mode = LinkMode(remote: true, at: now.addingTimeInterval(-600), by: "phone")
        state.readAt = now
        var awake = LinkAwake(until: nil, at: now, zone: TimeZone.current.identifier, answers: [])
        let ask = { (action: String, ago: TimeInterval) in LinkAsked(id: UUID(), action: action, at: now.addingTimeInterval(-ago)) }
        func refuse(_ result: String, _ action: String = "awake-set") {
            let one = ask(action, 5)
            state.talk.ask(one)
            var answered = awake
            answered.answers = [LinkAnswer(id: one.id, result: result)]
            state.talk.hear(answered, after: awake, seen: now)
        }
        switch name {
        case "off", "two": break
        case "old": awake.answers = nil
        case "old-on": awake.answers = nil; awake.until = end(9)
        case "sending": state.talk.ask(ask("awake-set", 1)); state.commandSending = true
        case "waiting": state.talk.ask(ask("awake-set", 5))
        case "no-answer": state.talk.ask(ask("awake-set", 60))
        case "never": state.talk.ask(ask("awake-set", 800))
        case "on": awake.until = end(1.2)
        case "on-tomorrow": awake.until = end(25)
        case "on-zone": awake.until = end(1.2); awake.zone = "America/New_York"
        case "lid": awake.lidOpenUntil = end(3)
        case "battery": awake.until = end(3); awake.battery = true
        case "stale": awake.until = end(3); awake.at = now.addingTimeInterval(-3000)
        case "stale-checking": awake.until = end(3); awake.at = now.addingTimeInterval(-3000); state.readAt = now.addingTimeInterval(-3600)
        case "stuck": awake.until = end(1); awake.stuck = true
        case "ending": awake.until = end(-0.01)
        case "ended-silent": awake.until = end(-0.4); awake.at = now.addingTimeInterval(-3000)
        case "unplugged": refuse(LinkAnswer.unplugged)
        case "overtaken": refuse(LinkAnswer.overtaken)
        case "late": refuse(LinkAnswer.late)
        case "not-sent":
            let one = ask("awake-set", 1); state.talk.ask(one)
            state.talk.notSent(one, why: "This iPhone is offline.", seen: now)
        case "change-refused": awake.until = end(3); refuse(LinkAnswer.batteryLow)
        default: fatalError(name)
        }
        state.awake = awake
        states = [first.id: state]
        if name == "two" {
            var other = state
            other.awake?.until = end(8)
            states[second.id] = other
        }
    }
}
