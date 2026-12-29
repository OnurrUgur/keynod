import Verqod
import CryptoKit
import Foundation

/// Keeps secret metadata in memory and mirrors it to
/// ~/Library/Application Support/Keynod/vault.json.
/// Concealed values never touch disk here — they live in the Keychain via `Vault`.
final class Store: ObservableObject {
    static let shared = Store()
    /// Set by AppDelegate before the first store access. Recovery/candidate
    /// processes must never generate a replacement protected key.
    private static var startupMode:UpdateGuard.StartupMode = .normal
    static func configureStartupMode(_ mode:UpdateGuard.StartupMode) {startupMode=mode}
    private var requiresExistingProtectedKeys:Bool
    /// After this version proved itself, or macOS approved opening the vault:
    /// from here on it saves like any other start.
    func confirmStartup() {requiresExistingProtectedKeys=false}

    @Published private(set) var items: [Secret] = []
    /// False when `vault.json` has no valid seal (see `VaultSeal`): the command
    /// line then releases nothing until the user confirms the vault in the app.
    @Published private(set) var trusted = true
    /// Why the seal key is unavailable, if it is.
    private(set) var sealProblem: String?
    /// A failed load is not a new empty vault. Keep the original bytes untouched.
    @Published private(set) var loadProblem: String?
    @Published var updateInProgress = false
    @Published private(set) var editProblem: String?
    /// Set while the newest edits are only in memory. Cleared by a save that works.
    @Published private(set) var saveProblem: String?
    private var persistedMetadata: VaultSeal.MetadataState = .absent

    var editBlocked: Bool { updateInProgress || loadProblem != nil || sealProblem != nil }
    /// Used only after real startup and after a durable save at handoff.
    /// Re-read the exact sealed record; the in-memory trust bit alone is insufficient.
    var healthyForUpdate: Bool {
        trusted && loadProblem == nil && sealProblem == nil && persistedMetadata.readyForUpdate &&
            VaultSeal.loadMetadata(at: fileURL, key: sealKey) == persistedMetadata
    }
    /// Recovery additionally verifies the current DPK key, not just the
    /// in-memory copy loaded during startup.
    var healthyProtectedContinuity:Bool {
        guard healthyForUpdate,let key=try? VaultSealKey.key.loadProtected() else{return false}
        return VaultSeal.loadMetadata(at:fileURL,key:key)==persistedMetadata
    }
    var mayPrepareUpdate: Bool {
        trusted && loadProblem == nil && sealProblem == nil && sealKey != nil &&
            VaultSeal.loadMetadata(at: fileURL, key: sealKey) == persistedMetadata
    }


    let fileURL: URL
    private var pendingSave: DispatchWorkItem?
    private let sealKey: SymmetricKey?

    /// `KEYNOD_DATA_DIR` (Debug builds only, or test builds compiled with
    /// KEYNOD_ALLOW_DATA_DIR) points the app and the command at a throwaway folder.
    /// A Release build ignores it, so a second copy can't be started on a
    /// prepared folder.
    static var dataDirOverride: String? {
        #if DEBUG || KEYNOD_ALLOW_DATA_DIR
        return ProcessInfo.processInfo.environment["KEYNOD_DATA_DIR"]
        #else
        return nil
        #endif
    }

    /// Shared with the CLI, which must not create or load the store. Built from
    /// the account's home folder, not `HOME` or `CFFIXED_USER_HOME`.
    static var dataDir: URL {
        if let override = dataDirOverride { return URL(fileURLWithPath: override) }
        let home = getpwuid(getuid()).flatMap { $0.pointee.pw_dir.map { String(cString: $0) } } ?? NSHomeDirectory()
        // A development build keeps its own folder (see `DevMode`).
        return URL(fileURLWithPath: home).appendingPathComponent("Library/Application Support/\(DevMode.folderName)",
                                                                 isDirectory: true)
    }

    private init() {
        requiresExistingProtectedKeys=Self.startupMode.requiresExistingKeys
        if !requiresExistingProtectedKeys {Self.makeDataDir()}
        fileURL = Self.dataDir.appendingPathComponent("vault.json")
        do {
            // The prior host must have stored these keys. A replacement must
            // not create new ones and claim continuity after a keychain loss.
            if requiresExistingProtectedKeys {
                sealKey = try VaultSealKey.key.loadProtected()
            } else {
                sealKey = try VaultSealKey.key.loadOrCreate().key
            }
        } catch {
            sealKey = nil
            sealProblem = "\(error)"
            NSLog("%@", "Keynod: no vault seal key: \(error)")
        }
        load()
    }

    /// The user confirmed (with Touch ID, in the app) that the secrets listed are theirs.
    func trustCurrentVault(admittedParent:UpdateAdmissionGate.Request?=nil) {
        guard let work=mutationPermit(admittedParent) else{return}
        defer{CLIServer.shared.updateAdmission.finish(work)}
        trusted = true
        if !saveNow() { trusted = false }
    }

    /// Creates the data folder readable by this user only (0700). A folder
    /// that already exists is left as it is here; the CLI server tightens it.
    static func makeDataDir() {
        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
    }

    // MARK: Queries

    func secret(_ id: UUID) -> Secret? { items.first { $0.id == id } }

    /// All secrets, sorted alphabetically by title.
    var secrets: [Secret] {
        items.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// Another secret with the same website host and username as this one.
    func duplicateLogin(of id: UUID) -> Secret? {
        guard let me = secret(id)?.loginIdentity else { return nil }
        return secrets.first { $0.id != id && $0.loginIdentity.map { $0 == me } == true }
    }

    // MARK: Mutations
    // Existing authenticated CLI/backup work may finish through its parent
    // permit during drain. New UI mutations cannot start after drain begins.
    private func mutationPermit(_ parent:UpdateAdmissionGate.Request?=nil)->UpdateAdmissionGate.Request? {
        guard loadProblem == nil, sealProblem == nil else {
            editProblem = "Vault metadata could not be loaded safely. Restore a trusted backup or restart after resolving the problem."
            return nil
        }
        let gate=CLIServer.shared.updateAdmission
        if let parent { return gate.retainContinuation(of:parent) }
        guard let permit = gate.admit() else {
            editProblem = "Keynod is preparing an update; this edit was not saved. Try again after the update or restart."
            return nil
        }
        editProblem = nil
        return permit
    }

    func update(_ id: UUID, text: String) {
        guard let work=mutationPermit() else{return}
        defer{CLIServer.shared.updateAdmission.finish(work)}
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].text != text else { return }
        items[i].text = text
        items[i].updatedAt = Date()
        scheduleSave()
    }

    @discardableResult
    func delete(_ id: UUID,admittedParent:UpdateAdmissionGate.Request?=nil)->Bool {
        guard let work=mutationPermit(admittedParent) else{return false}
        defer{CLIServer.shared.updateAdmission.finish(work)}
        if let item = secret(id) {
            for field in item.fields where field.concealed { try? Vault.delete(field.id) }
        }
        items.removeAll { $0.id == id }
        scheduleSave()
        return true
    }

    /// Concealed `values` (keyed by field id) go to the Vault first; if any
    /// write fails nothing is added.
    @discardableResult
    func addSecret(title: String, fields: [SecretField], values: [UUID: Data] = [:],admittedParent:UpdateAdmissionGate.Request?=nil) throws -> Secret {
        try insertSecret(Secret(title: title, fields: fields), values: values,admittedParent:admittedParent)
    }

    /// Adds an existing secret (backup import) with its concealed values.
    @discardableResult
    func insertSecret(_ secret: Secret, values: [UUID: Data],admittedParent:UpdateAdmissionGate.Request?=nil) throws -> Secret {
        guard let work=mutationPermit(admittedParent) else{throw Vault.Message("Keynod is preparing an update; please try again shortly.")}
        defer{CLIServer.shared.updateAdmission.finish(work)}
        var secret = secret
        var written: [UUID] = []
        do {
            for (fieldID, data) in values where secret.fields.contains(where: { $0.id == fieldID && $0.concealed }) {
                try Vault.set(data, for: fieldID)
                written.append(fieldID)
            }
            for id in written { if let j = secret.fields.firstIndex(where: { $0.id == id }) { secret.fields[j].hasValue = true } }
        } catch {
            written.forEach { try? Vault.delete($0) }
            throw error
        }
        items.append(secret)
        scheduleSave()
        return secret
    }

    func addField(_ field: SecretField, value: Data? = nil, to id: UUID) throws {
        guard let work=mutationPermit() else{throw Vault.Message("Keynod is preparing an update; please try again shortly.")}
        defer{CLIServer.shared.updateAdmission.finish(work)}
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        var field = field
        if field.concealed, let value { try Vault.set(value, for: field.id); field.hasValue = true }
        items[i].fields.append(field)
        touch(i)
    }

    /// Plain metadata only: label, and the value of a non-concealed field.
    func updateField(_ fieldID: UUID, in id: UUID, label: String? = nil, plainValue: String? = nil) {
        guard let work=mutationPermit() else{return}
        defer{CLIServer.shared.updateAdmission.finish(work)}
        guard let i = items.firstIndex(where: { $0.id == id }),
              let j = items[i].fields.firstIndex(where: { $0.id == fieldID }) else { return }
        if let label { items[i].fields[j].label = label }
        if let plainValue, !items[i].fields[j].concealed { items[i].fields[j].value = plainValue }
        touch(i)
    }

    /// Writes a concealed value straight to the Vault; it never touches `vault.json`.
    func setConcealedValue(_ data: Data, fieldID: UUID, in id: UUID, filename: String? = nil) throws {
        guard let work=mutationPermit() else{throw Vault.Message("Keynod is preparing an update; please try again shortly.")}
        defer{CLIServer.shared.updateAdmission.finish(work)}
        guard let i = items.firstIndex(where: { $0.id == id }),
              let j = items[i].fields.firstIndex(where: { $0.id == fieldID && $0.concealed }) else { return }
        try Vault.set(data, for: fieldID)
        items[i].fields[j].hasValue = true
        if let filename { items[i].fields[j].filename = filename }
        touch(i)
    }

    func removeField(_ fieldID: UUID, from id: UUID) {
        guard let work=mutationPermit() else{return}
        defer{CLIServer.shared.updateAdmission.finish(work)}
        guard let i = items.firstIndex(where: { $0.id == id }),
              let j = items[i].fields.firstIndex(where: { $0.id == fieldID }) else { return }
        if items[i].fields[j].concealed { try? Vault.delete(fieldID) }
        items[i].fields.remove(at: j)
        touch(i)
    }

    private func touch(_ i: Int) {
        items[i].updatedAt = Date()
        scheduleSave()
    }

    // MARK: Persistence

    /// True when `vault.json` exists but can't be read or decoded.
    var canStartOver: Bool {
        guard !updateInProgress, sealProblem == nil, loadProblem != nil else { return false }
        return persistedMetadata == .unreadable || persistedMetadata == .corrupt
    }

    /// Moves an unreadable `vault.json` aside, never over another file, and
    /// starts with an empty list so a backup can be imported.
    func startOverKeepingOriginal() {
        guard canStartOver else { return }
        // The file may have been restored while the question was open.
        switch VaultSeal.loadMetadata(at: fileURL, key: sealKey) {
        case .unreadable, .corrupt: break
        case .absent, .loaded:
            loadProblem = nil
            trusted = true
            load()
            return
        }
        guard VaultSeal.setAside(fileURL) != nil else {
            loadProblem = "The unreadable vault file could not be moved aside. It is unchanged."
            return
        }
        items = []
        persistedMetadata = .absent
        loadProblem = nil
        editProblem = nil
        trusted = true
    }

    private func load() {
        persistedMetadata = VaultSeal.loadMetadata(at:fileURL,key:sealKey,tightenPermissions:!requiresExistingProtectedKeys)
        switch persistedMetadata {
        case .absent:
            // A fresh normal install may start empty; a replacement is
            // unhealthy without a sealed file, even if the vault was empty.
            if requiresExistingProtectedKeys {
                trusted = false
                loadProblem = "The vault metadata is missing."
            }
        case .loaded(let decoded, let sealed):
            items = decoded
            trusted = requiresExistingProtectedKeys ? sealed : VaultSeal.trusted(sealed: sealed, secretCount: decoded.count)
            if requiresExistingProtectedKeys && !sealed {loadProblem="The vault metadata's protected seal could not be verified."}
            if !trusted { NSLog("%@", "Keynod: vault.json has no valid seal; the command line releases nothing until it is confirmed") }
        case .unreadable, .corrupt:
            trusted = false
            loadProblem = "The vault metadata could not be read or decoded. The original file is unchanged."
        }
        if sealProblem != nil { trusted = false }
    }

    private func scheduleSave(after delay: TimeInterval = 0.4) {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    @discardableResult
    func saveNow() -> Bool {
        pendingSave?.cancel()
        pendingSave = nil
        // A candidate/recovery launch may not rewrite vault metadata while
        // its startup admission gate remains sealed.
        guard !(requiresExistingProtectedKeys && updateInProgress),
              loadProblem == nil, sealProblem == nil, let sealKey else { return false }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let list = try? encoder.encode(items) else { return false }
        do {
            persistedMetadata=try VaultSeal.saveMetadata(at:fileURL,list:list,key:sealKey,
                trusted:trusted,expected:persistedMetadata)
            saveProblem=nil
            return true
        }catch VaultSeal.MetadataSaveFailure.changed{
            trusted=false
            loadProblem="Vault metadata changed outside Keynod. The file has not been overwritten."
        }catch{
            // A full disk, for example. While the file is still the one last
            // saved, the edits stay in memory and the next save tries again.
            if VaultSeal.loadMetadata(at:fileURL,key:sealKey)==persistedMetadata {
                saveProblem="Your latest changes are not saved yet. Keynod keeps trying; check for free disk space and don't quit until this message is gone."
                scheduleSave(after:5)
            }else{
                trusted=false
                loadProblem="Vault metadata could not be durably written and verified."
            }
        }
        return false
    }
}
