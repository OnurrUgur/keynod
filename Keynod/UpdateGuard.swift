import Foundation
import Security
import Verqod

/// What the app and its `keynod` command need to know about an update that is
/// under way or was not finished. Verqod owns the marker file and its rules.
enum UpdateGuard {
    struct Failure: Error, CustomStringConvertible {
        var description = "Keynod is updating or has an unfinished update. Open Keynod yourself to see what to do; it was not started automatically."
        var pausedRequests = "Keynod update or recovery has paused vault requests. Review the Keynod app before retrying."
        static let unreadable = Failure(description: "Keynod can't read its update folder, ~/Library/Application Support/Verqod. Open Keynod yourself to see what to do; it was not started automatically.",
                                        pausedRequests: "Keynod can't read its update folder, ~/Library/Application Support/Verqod, so vault requests are paused. Quit Keynod and open it again.")
    }
    enum StartupMode: Equatable {
        case normal, candidate, recovery
        /// A new or unconfirmed version must never create replacement keys.
        var requiresExistingKeys: Bool { self != .normal }
        var requiresSealedAdmission: Bool { self != .normal }
    }

    /// The identifier in the updater configuration that is sealed in this
    /// executable's signature. Nil in a build without one: it can neither start
    /// nor finish an update, so a stray marker must not close its vault.
    private static let sealedProduct: String? = sealed.product
    /// `known` is false when the signature could not be read at all. Then nobody
    /// can say that this build has no updater, and Verqod decides how to start.
    private static let sealed: (product: String?, known: Bool) = {
        var code: SecCode?, staticCode: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let values = info as? [String: Any] else { return (nil, false) }
        guard let plist = values[kSecCodeInfoPList as String] as? [String: Any],
              let configuration = plist["VerqodConfiguration"] else { return (nil, true) }
        let product = (configuration as? [String: Any])?["HostBundleIdentifier"] as? String
        return (product, product != nil)
    }()
    private static var marker: VerqodUpdateMarker? { sealedProduct.flatMap { try? VerqodUpdateMarker.standard(product: $0) } }

    /// False in every build that has no updater. Then nothing below ever stops it.
    static var isConfigured: Bool { sealedProduct != nil || !sealed.known }
    static var isClear: Bool { obstacle == nil }
    /// Why the command may not start the app now, or nil.
    static var obstacle: Failure? {
        guard isConfigured else { return nil }
        switch marker?.status() {
        case .clear: return nil
        case .pending: return Failure()
        case .unavailable, nil: return .unreadable
        }
    }

    /// Requests need no pending update, or this process's explicit approval.
    static func admitsRequests(isClear: Bool, vaultAccessGranted: Bool) -> Bool { isClear || vaultAccessGranted }

    /// Starts the app from the command line. No update can begin between the
    /// check and the start.
    static func withLaunchPermit(_ launch: () throws -> Void) throws {
        guard isConfigured else { return try launch() }
        guard let product = sealedProduct, let marker else { throw Failure.unreadable }
        var launchError: (any Error)?
        do {
            try marker.createStandardDirectory(product: product)
            try marker.withLaunchPermit { do { try launch() } catch { launchError = error } }
        } catch { throw obstacle ?? .unreadable }
        if let launchError { throw launchError }
    }

    /// Quitting is safe before a helper exists, once it waits for this exit, and
    /// after an unclear outcome when it is gone.
    static func mayQuit(phase: VerqodUpdater.Phase, helperActive: Bool) -> Bool {
        switch phase {
        case .idle, .checking, .downloading, .restarting: return true
        case .finishingWork, .verifying, .cancelling: return false
        case .recovery: return !helperActive
        }
    }
    /// Only when it is certain. A folder that can't be read must neither close
    /// Keynod silently nor keep it from quitting: `launch` repairs or explains it.
    static var helperIsActive: Bool { marker?.helperActivity() == .active }
}
