import Foundation

/// Anything that can perform P-256 ECDH with the vehicle's public key without exposing the client
/// private key. Implemented by the Secure Enclave key (production) and a software key (tests).
protocol VehicleKeyAgreement: Sendable {
    /// ENCODE_PUBLIC(C) = 0x04 || X || Y (65 bytes).
    var publicKeyX963: Data { get }
    /// Raw 32-byte X coordinate of the ECDH shared point.
    func sharedSecretX(withVehiclePublicKey x963: Data) throws -> Data
}

enum DomainSessionError: Error, Equatable {
    case keyNotPaired
    case malformedSessionInfo
    case sessionInfoAuthenticationFailed
    case counterExhausted
    case responseReplayed
    case responseAuthenticationFailed
    case staleSessionInfo
}

/// Client-side ("Signer") state for one vehicle domain, mirroring vehicle-command
/// internal/authentication/signer.go and peer.go.
struct DomainSession {
    let domain: Domain
    let vin: Data
    let sessionKey: SessionKey
    let vehiclePublicKey: Data
    let clientPublicKey: Data

    private(set) var epoch: Data
    private(set) var counter: UInt32
    /// Local wall-clock instant corresponding to vehicle clock time 0 for this epoch.
    private(set) var timeZero: Date
    private var lastClockTime: UInt32

    /// Command lifetime. vehicle-command uses 5 s; short lifetimes limit replay windows.
    static let commandLifetime: TimeInterval = 5

    /// Builds a session from an authenticated handshake response.
    /// - Parameters:
    ///   - challenge: the request UUID the vehicle echoed (used as TAG_CHALLENGE).
    ///   - receivedAt: when the response arrived (used to sync the vehicle clock).
    init(domain: Domain, vin: String, key: VehicleKeyAgreement, encodedSessionInfo: Data,
         tag: Data, challenge: Data, receivedAt: Date = Date()) throws {
        let info: SessionInfo
        do { info = try SessionInfo(encodedSessionInfo) } catch { throw DomainSessionError.malformedSessionInfo }
        guard info.status == .ok else { throw DomainSessionError.keyNotPaired }
        guard info.publicKey.count == 65, info.publicKey.first == 0x04, info.epoch.count == 16 else {
            throw DomainSessionError.malformedSessionInfo
        }
        let shared = try key.sharedSecretX(withVehiclePublicKey: info.publicKey)
        let sessionKey = SessionKey(sharedSecretX: shared)
        let vinData = Data(vin.utf8)
        do {
            try sessionKey.verifySessionInfo(vin: vinData, challenge: challenge,
                                             encodedSessionInfo: encodedSessionInfo, tag: tag)
        } catch {
            throw DomainSessionError.sessionInfoAuthenticationFailed
        }
        self.domain = domain
        self.vin = vinData
        self.sessionKey = sessionKey
        self.vehiclePublicKey = info.publicKey
        self.clientPublicKey = key.publicKeyX963
        self.epoch = info.epoch
        self.counter = info.counter
        self.lastClockTime = info.clockTime
        self.timeZero = receivedAt.addingTimeInterval(-TimeInterval(info.clockTime))
    }

    /// Applies an authenticated session-info update (e.g. attached to a sync fault). Never rolls
    /// the counter back within an epoch (protocol.md "Recovering from synchronization errors").
    mutating func update(encodedSessionInfo: Data, tag: Data, challenge: Data, receivedAt: Date = Date()) throws {
        do {
            try sessionKey.verifySessionInfo(vin: vin, challenge: challenge,
                                             encodedSessionInfo: encodedSessionInfo, tag: tag)
        } catch {
            throw DomainSessionError.sessionInfoAuthenticationFailed
        }
        let info = try SessionInfo(encodedSessionInfo)
        guard info.publicKey == vehiclePublicKey else { throw DomainSessionError.malformedSessionInfo }
        // Mirrors signer.go UpdateSessionInfo: ignore stale info from the same epoch; otherwise adopt
        // the new epoch/clock and only ever move the counter forward.
        guard info.epoch != epoch || lastClockTime <= info.clockTime else { throw DomainSessionError.staleSessionInfo }
        if counter < info.counter { counter = info.counter }
        epoch = info.epoch
        lastClockTime = info.clockTime
        timeZero = receivedAt.addingTimeInterval(-TimeInterval(info.clockTime))
    }

    struct SealedCommand {
        let message: RoutableMessage
        /// Request hash used to authenticate the vehicle's encrypted response:
        /// SIGNATURE_TYPE_AES_GCM_PERSONALIZED || request GCM tag.
        let requestHash: Data
        let counter: UInt32
    }

    /// Encrypts `plaintext` (a VCSEC.UnsignedMessage or CarServer.Action) into a RoutableMessage
    /// (protocol.md "AES-GCM encryption"; signer.go Encrypt / encryptWithCounter).
    mutating func seal(_ plaintext: Data, flags: UInt32 = RoutableMessage.flagEncryptResponse,
                       routingAddress: Data, uuid: Data, now: Date = Date(),
                       nonceForTesting: Data? = nil) throws -> SealedCommand {
        guard counter < UInt32.max else { throw DomainSessionError.counterExhausted }
        counter += 1
        let expiresAt = UInt32(max(0, now.addingTimeInterval(Self.commandLifetime).timeIntervalSince(timeZero)))

        var meta = Metadata()
        try meta.add(.signatureType, byte: SignatureType.aesGCMPersonalized.rawValue)
        try meta.add(.domain, byte: UInt8(domain.rawValue))
        try meta.add(.personalization, vin)
        try meta.add(.epoch, epoch)
        try meta.add(.expiresAt, uint32: expiresAt)
        try meta.add(.counter, uint32: counter)
        if flags > 0 { try meta.add(.flags, uint32: flags) }

        let sealed = try sessionKey.seal(plaintext, associatedData: meta.checksum, nonce: nonceForTesting)
        let signature = AESGCMPersonalizedSignature(epoch: epoch, nonce: sealed.nonce, counter: counter,
                                                    expiresAt: expiresAt, tag: sealed.tag)
        let message = RoutableMessage(
            to: .domain(domain.rawValue),
            from: .routingAddress(routingAddress),
            payload: .protobuf(sealed.ciphertext),
            signatureData: SignatureData(signerPublicKey: clientPublicKey, kind: .aesGCMPersonalized(signature)),
            uuid: uuid,
            flags: flags)
        var requestHash = Data([SignatureType.aesGCMPersonalized.rawValue])
        requestHash.append(sealed.tag)
        return SealedCommand(message: message, requestHash: requestHash, counter: counter)
    }

    /// Decrypts an encrypted vehicle response (protocol.md "Response decryption"; peer.go
    /// responseMetadata; signer.go Decrypt). The caller owns the per-request replay window.
    func open(response: RoutableMessage, requestHash: Data, window: inout SlidingWindow) throws -> Data {
        guard case .aesGCMResponse(let gcm)? = response.signatureData?.kind else {
            throw DomainSessionError.responseAuthenticationFailed
        }
        guard gcm.nonce.count == 12 else { throw SessionCryptoError.invalidNonceLength }
        var meta = Metadata()
        try meta.add(.signatureType, byte: SignatureType.aesGCMResponse.rawValue)
        try meta.add(.domain, byte: UInt8(truncatingIfNeeded: response.from?.domain?.rawValue ?? 0))
        try meta.add(.personalization, vin)
        try meta.add(.counter, uint32: gcm.counter)
        try meta.add(.flags, uint32: response.flags)
        try meta.add(.requestHash, requestHash)
        try meta.add(.fault, uint32: response.status?.faultRaw ?? 0)
        let plaintext: Data
        do {
            plaintext = try sessionKey.open(ciphertext: response.protobufPayload ?? Data(), nonce: gcm.nonce,
                                            tag: gcm.tag, associatedData: meta.checksum)
        } catch {
            throw DomainSessionError.responseAuthenticationFailed
        }
        guard window.accept(gcm.counter) else { throw DomainSessionError.responseReplayed }
        return plaintext
    }
}
