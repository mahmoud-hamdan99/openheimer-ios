import CryptoKit
import Foundation
import Security

/// Client key backed by the Secure Enclave. The private scalar is generated inside the Secure
/// Enclave and can never leave it; we only hold an opaque, device-bound, encrypted handle
/// (`dataRepresentation`) that only this iPhone's Secure Enclave can use.
final class SecureEnclaveVehicleKey: VehicleKeyAgreement, @unchecked Sendable {
    private let privateKey: SecureEnclave.P256.KeyAgreement.PrivateKey
    let publicKeyX963: Data

    init(_ key: SecureEnclave.P256.KeyAgreement.PrivateKey) {
        privateKey = key
        publicKeyX963 = key.publicKey.x963Representation
    }

    var dataRepresentation: Data { privateKey.dataRepresentation }

    func sharedSecretX(withVehiclePublicKey x963: Data) throws -> Data {
        let vehicle = try P256.KeyAgreement.PublicKey(x963Representation: x963)
        let secret = try privateKey.sharedSecretFromKeyAgreement(with: vehicle)
        return secret.withUnsafeBytes { Data($0) }
    }
}

/// Software key. Used for unit tests and the iOS Simulator (which has no Secure Enclave).
final class SoftwareVehicleKey: VehicleKeyAgreement, @unchecked Sendable {
    let privateKey: P256.KeyAgreement.PrivateKey
    let publicKeyX963: Data

    init(_ key: P256.KeyAgreement.PrivateKey = P256.KeyAgreement.PrivateKey()) {
        privateKey = key
        publicKeyX963 = key.publicKey.x963Representation
    }

    func sharedSecretX(withVehiclePublicKey x963: Data) throws -> Data {
        let vehicle = try P256.KeyAgreement.PublicKey(x963Representation: x963)
        let secret = try privateKey.sharedSecretFromKeyAgreement(with: vehicle)
        return secret.withUnsafeBytes { Data($0) }
    }
}

enum KeyStorage: String, Codable, Sendable {
    case secureEnclave
    case software

    var title: String {
        switch self {
        case .secureEnclave: return "Secure Enclave"
        case .software: return "Software (Simulator only)"
        }
    }
}

/// Creates, loads and deletes Openheimer's single vehicle key.
enum KeyStore {
    private static let account = "vehicle-key.v1"
    private static let kindAccount = "vehicle-key-kind.v1"

    enum KeyStoreError: Error, Equatable {
        case secureEnclaveUnavailable
        case accessControlCreationFailed
        case corruptKey
    }

    static func load() throws -> (key: VehicleKeyAgreement, storage: KeyStorage)? {
        guard let blob = try Keychain.get(account: account) else { return nil }
        let kind = (try Keychain.get(account: kindAccount)).flatMap { KeyStorage(rawValue: String(decoding: $0, as: UTF8.self)) }
        switch kind {
        case .secureEnclave?:
            do {
                return (SecureEnclaveVehicleKey(try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: blob)), .secureEnclave)
            } catch {
                throw KeyStoreError.corruptKey
            }
        case .software?:
            do {
                return (SoftwareVehicleKey(try P256.KeyAgreement.PrivateKey(rawRepresentation: blob)), .software)
            } catch {
                throw KeyStoreError.corruptKey
            }
        case nil:
            throw KeyStoreError.corruptKey
        }
    }

    /// Generates a new key, replacing any existing one.
    ///
    /// Access control is `.privateKeyUsage` only, deliberately *without* `.userPresence` or a
    /// biometry flag: Siri / Shortcuts run the door intent in the background, where Face ID cannot
    /// be presented (LAError.notInteractive). The gate instead is the intent's
    /// `.requiresLocalDeviceAuthentication` policy plus `WhenUnlockedThisDeviceOnly`, i.e. the key is
    /// only usable while this iPhone is unlocked.
    static func create() throws -> (key: VehicleKeyAgreement, storage: KeyStorage) {
        delete()
        #if targetEnvironment(simulator)
        let key = SoftwareVehicleKey()
        try Keychain.set(key.privateKey.rawRepresentation, account: account)
        try Keychain.set(Data(KeyStorage.software.rawValue.utf8), account: kindAccount)
        return (key, .software)
        #else
        guard SecureEnclave.isAvailable else { throw KeyStoreError.secureEnclaveUnavailable }
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, &error) else {
            throw KeyStoreError.accessControlCreationFailed
        }
        let privateKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(compactRepresentable: false, accessControl: access)
        let key = SecureEnclaveVehicleKey(privateKey)
        try Keychain.set(key.dataRepresentation, account: account)
        try Keychain.set(Data(KeyStorage.secureEnclave.rawValue.utf8), account: kindAccount)
        return (key, .secureEnclave)
        #endif
    }

    static func delete() {
        Keychain.delete(account: account)
        Keychain.delete(account: kindAccount)
    }
}
