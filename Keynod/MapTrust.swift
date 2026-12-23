import CryptoKit
import Foundation

/// The project mapping files (`keynod.toml`) the user allowed with `keynod allow`.
/// Kept by the app in `allowed-maps.json` in the data folder and sealed with a key
/// derived from the vault seal key (see `MapGrants`): a list that doesn't check allows nothing, so
/// a process that edits the file can't allow a mapping without the approval.
/// Used from the CLI server's threads.
final class MapTrust {
    static let shared = MapTrust()

    private let lock = NSLock()
    private let fileURL = Store.dataDir.appendingPathComponent("allowed-maps.json")
    private var loaded = false
    private var key: SymmetricKey?
    private var keyProblem: String?
    private var grants: [MapGrants.Grant] = []

    /// How the mapping file at `path` (its real path) came to be allowed with exactly these
    /// contents: itself, or through the main checkout of the git worktree it is in. Nil when it isn't.
    func allowance(path: String, digest: String) -> MapGrants.Allowance? {
        // The git files are read outside the lock: macOS may ask before the app reads in Documents.
        MapGrants.allowance(current(), path: path, digest: digest, mainCheckout: { GitWorktree.main(of: $0) })
    }

    private func current() -> [MapGrants.Grant] {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return grants
    }

    /// The mapping file (this one, or its main checkout's) for which the user saw every one of `fields`
    /// in full when allowing these contents. Nil when there is none.
    func covering(path: String, digest: String, fields: [MapGrants.Reviewed]) -> String? {
        MapGrants.covering(current(), path: path, digest: digest, fields: fields, mainCheckout: { GitWorktree.main(of: $0) })
    }

    /// Allows these contents of the mapping file at `path`, replacing an older allowance for it.
    /// `reviewed` holds the fields the user looked through, when the dialog couldn't name them all.
    func allow(path: String, digest: String, reviewed: [MapGrants.Reviewed]?) throws {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        let updated = MapGrants.allowing(grants, path: path, digest: digest, reviewed: reviewed)
        try write(updated)
        grants = updated
    }

    /// Takes the allowance for `path` away. False when there was none.
    func deny(path: String) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        // Without the list, "wasn't allowed" could be wrong: an allowance would come back
        // once the key can be read again.
        guard loaded else { throw CLIError("no seal key (\(keyProblem ?? "unknown reason")); try again") }
        let updated = MapGrants.removing(grants, path: path)
        guard updated.count != grants.count else { return false }
        try write(updated)
        grants = updated
        return true
    }

    /// Reads the list once its key is available. A key that can't be read (for example while
    /// the keychain isn't ready yet after login) is tried again on the next request, so a
    /// passing problem doesn't turn project mappings off until the app restarts.
    private func loadIfNeeded() {
        guard !loaded else { return }
        do {
            key = MapGrants.key(from: try VaultSealKey.key.loadOrCreate().key)
        } catch {
            keyProblem = "\(error)"
            NSLog("%@", "Keynod: no seal key for allowed project mappings (will try again): \(error)")
            return
        }
        loaded = true
        keyProblem = nil
        guard let data = try? Data(contentsOf: fileURL) else { return }
        if let opened = MapGrants.open(data, key: key) {
            grants = opened
        } else {
            NSLog("Keynod: allowed-maps.json has no valid seal; no project mapping is allowed until it is allowed again")
        }
    }

    private func write(_ list: [MapGrants.Grant]) throws {
        guard let key else { throw CLIError("no seal key (\(keyProblem ?? "unknown reason"))") }
        guard let data = MapGrants.seal(list, key: key) else { throw CLIError("could not encode the list") }
        Store.makeDataDir()
        try data.write(to: fileURL, options: .atomic)
        chmod(fileURL.path, 0o600)
    }
}
