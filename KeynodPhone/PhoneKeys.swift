import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// The iPhone's three Secure Enclave keys (`approve`, `field`, `deny`) for each paired Mac, and its
/// record of those Macs. Every pairing has keys of its own, so unpairing one leaves the others alone.
///
/// On a real device the keys live in the Secure Enclave: `approve` and `field` require Face ID
/// (`.biometryCurrentSet`), while `deny` needs no Face ID so a notification action can deny quickly.
/// In the iOS Simulator, software keys stand in so the flow can still be tested.
struct PhoneKeys {
    private static let service = Bundle.main.bundleIdentifier ?? "dev.keynod.phone"

    private enum Account: String, CaseIterable {
        case approve, field, deny
    }

    /// The one Mac an older version paired, with its keys under the plain account names.
    private static let firstMac = "mac"
    /// Every Mac paired since, as one list.
    private static let laterMacs = "macs"

    /// Which pairing's keys (`PairedMac.slot`).
    let slot: String?

    private func name(_ account: Account) -> String { slot.map { "\(account.rawValue).\($0)" } ?? account.rawValue }

    private enum Storage: UInt8 {
        case enclave = 0x01
        case software = 0x02
    }

    struct PublicKeys {
        let approve: Data
        let field: Data
        let deny: Data
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String

        init(_ description: String) { self.description = description }

        init(status: OSStatus) {
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "unknown error"
            description = "Keychain error: \(message) (\(status))"
        }

        static let unusableKeys = Failure(
            "This iPhone's keys can't be used any more, probably because Face ID changed. Unpair and pair again.")
    }

    func createKeys() throws -> PublicKeys {
        deleteKeys()
        do {
            #if targetEnvironment(simulator)
            return try createSoftwareKeys()
            #else
            return try createEnclaveKeys()
            #endif
        } catch {
            deleteKeys()
            throw error
        }
    }

    private func createEnclaveKeys() throws -> PublicKeys {
        guard SecureEnclave.isAvailable else {
            throw Failure("This iPhone has no Secure Enclave, which Keynod needs to keep its keys safe.")
        }
        let guarded = try Self.accessControl(kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                        [.privateKeyUsage, .biometryCurrentSet])
        let open = try Self.accessControl(kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage)
        let approve = try SecureEnclave.P256.Signing.PrivateKey(accessControl: guarded)
        let field = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: guarded)
        let deny = try SecureEnclave.P256.Signing.PrivateKey(accessControl: open)
        try save(.enclave, approve.dataRepresentation, as: .approve)
        try save(.enclave, field.dataRepresentation, as: .field)
        try save(.enclave, deny.dataRepresentation, as: .deny)
        return PublicKeys(approve: approve.publicKey.x963Representation,
                          field: field.publicKey.x963Representation,
                          deny: deny.publicKey.x963Representation)
    }

    #if targetEnvironment(simulator)
    private func createSoftwareKeys() throws -> PublicKeys {
        let approve = P256.Signing.PrivateKey()
        let field = P256.KeyAgreement.PrivateKey()
        let deny = P256.Signing.PrivateKey()
        try save(.software, approve.rawRepresentation, as: .approve)
        try save(.software, field.rawRepresentation, as: .field)
        try save(.software, deny.rawRepresentation, as: .deny)
        return PublicKeys(approve: approve.publicKey.x963Representation,
                          field: field.publicKey.x963Representation,
                          deny: deny.publicKey.x963Representation)
    }
    #endif

    private static func accessControl(_ protection: CFString, _ flags: SecAccessControlCreateFlags) throws -> SecAccessControl {
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, protection, flags, &error) else {
            if let error { throw error.takeRetainedValue() as Error }
            throw Failure("Couldn't set up key protection on this iPhone.")
        }
        return access
    }

    func approveKey(context: LAContext) throws -> LinkSigner {
        let (storage, bytes) = try loadKey(.approve)
        switch storage {
        case .enclave:
            return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: bytes, authenticationContext: context)
        case .software:
            return try Self.softwareSigner(bytes)
        }
    }

    func fieldKey(context: LAContext) throws -> LinkAgreer {
        let (storage, bytes) = try loadKey(.field)
        switch storage {
        case .enclave:
            return try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: bytes, authenticationContext: context)
        case .software:
            return try Self.softwareAgreer(bytes)
        }
    }

    func denyKey() throws -> LinkSigner {
        let (storage, bytes) = try loadKey(.deny)
        switch storage {
        case .enclave:
            return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: bytes)
        case .software:
            return try Self.softwareSigner(bytes)
        }
    }

    private static func softwareSigner(_ bytes: Data) throws -> LinkSigner {
        #if targetEnvironment(simulator)
        return try P256.Signing.PrivateKey(rawRepresentation: bytes)
        #else
        throw Failure.unusableKeys
        #endif
    }

    private static func softwareAgreer(_ bytes: Data) throws -> LinkAgreer {
        #if targetEnvironment(simulator)
        return try P256.KeyAgreement.PrivateKey(rawRepresentation: bytes)
        #else
        throw Failure.unusableKeys
        #endif
    }

    private func loadKey(_ account: Account) throws -> (Storage, Data) {
        guard let blob = try Self.read(name(account)), let tag = blob.first, let storage = Storage(rawValue: tag) else {
            throw Failure("This iPhone's keys are missing. Unpair and pair again.")
        }
        return (storage, Data(blob.dropFirst()))
    }

    func deleteKeys() {
        for account in Account.allCases { Self.remove(name(account)) }
    }

    // MARK: The paired Macs

    /// Throws while the keychain can't be read (before the first unlock), so a part of the list is
    /// never taken for all of it.
    static func loadMacs() throws -> [PairedMac] {
        let first = try read(firstMac).flatMap { try? LinkCoding.decode(PairedMac.self, from: $0) }
        let later = try read(laterMacs).flatMap { try? LinkCoding.decode([PairedMac].self, from: $0) }
        return (first.map { [$0] } ?? []) + (later ?? [])
    }

    static func saveMacs(_ macs: [PairedMac]) throws {
        try store(try LinkCoding.encode(macs.filter { $0.slot != nil }), as: laterMacs)
        if !macs.contains(where: { $0.slot == nil }) { remove(firstMac) }
    }

    private static func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    private func save(_ storage: Storage, _ representation: Data, as account: Account) throws {
        try Self.store(Data([storage.rawValue]) + representation, as: name(account))
    }

    private static func store(_ data: Data, as account: String) throws {
        // Updated in place, so what was stored is never gone when the new value can't be written.
        let values: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(query(account) as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(account).merging(values) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    private static func read(_ account: String) throws -> Data? {
        var attributes = query(account)
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure(status: status) }
        return data
    }

    private static func remove(_ account: String) {
        let status = SecItemDelete(query(account) as CFDictionary)
        if status != errSecSuccess, status != errSecItemNotFound {
            phoneLog("couldn't remove \(account) from the keychain (\(status))")
        }
    }
}
