import Foundation

// Field numbers: teslamotors/vehicle-command pkg/protocol/protobuf/universal_message.proto
// and signatures.proto (Apache-2.0). Only the fields Openheimer uses are modelled.

enum Domain: UInt32, Sendable, CustomStringConvertible {
    case broadcast = 0
    case vehicleSecurity = 2   // VCSEC: locks, closures, key whitelist
    case infotainment = 3      // CarServer: vehicle data such as drive state

    var description: String {
        switch self {
        case .broadcast: return "broadcast"
        case .vehicleSecurity: return "VCSEC"
        case .infotainment: return "Infotainment"
        }
    }
}

enum Destination: Equatable, Sendable {
    case domain(UInt32)
    case routingAddress(Data)

    func encoded() -> Data {
        var w = ProtoWriter()
        switch self {
        case .domain(let d): w.enumValue(1, Int32(bitPattern: d), force: true)
        case .routingAddress(let a): w.bytes(2, a, force: true)
        }
        return w.data
    }

    init?(_ f: ProtoFields) {
        switch f.oneofCase([1, 2]) {
        case 1: self = .domain(f.uint32(1))
        case 2: self = .routingAddress(f.bytes(2) ?? Data())
        default: return nil
        }
    }

    var domain: Domain? {
        if case .domain(let raw) = self { return Domain(rawValue: raw) }
        return nil
    }

    var routingAddress: Data? {
        if case .routingAddress(let a) = self { return a }
        return nil
    }
}

/// UniversalMessage.MessageFault_E — protocol-layer faults (subset with user-facing meaning).
enum MessageFault: UInt32, Sendable {
    case none = 0
    case busy = 1
    case timeout = 2
    case unknownKeyID = 3
    case inactiveKey = 4
    case invalidSignature = 5
    case invalidTokenOrCounter = 6
    case insufficientPrivileges = 7
    case invalidDomains = 8
    case invalidCommand = 9
    case decoding = 10
    case internalError = 11
    case wrongPersonalization = 12
    case badParameter = 13
    case keychainIsFull = 14
    case incorrectEpoch = 15
    case ivIncorrectLength = 16
    case timeExpired = 17
    case notProvisionedWithIdentity = 18
    case couldNotHashMetadata = 19
    case timeToLiveTooLong = 20
    case remoteAccessDisabled = 21
    case remoteServiceAccessDisabled = 22
    case commandRequiresAccountCredentials = 23
    case requestMTUExceeded = 24
    case responseMTUExceeded = 25
    case repeatedCounter = 26
    case invalidKeyHandle = 27
    case requiresResponseEncryption = 28

    /// Faults where the vehicle rejected the request *before* executing it because client and
    /// vehicle session state disagree. Resending after a fresh, authenticated handshake is safe.
    var isSessionSyncFault: Bool {
        switch self {
        case .invalidSignature, .invalidTokenOrCounter, .incorrectEpoch, .timeExpired, .repeatedCounter:
            return true
        default:
            return false
        }
    }

    var userMessage: String {
        switch self {
        case .none: return "No error."
        case .busy: return "The car is busy. Try again in a moment."
        case .timeout: return "A vehicle system did not respond."
        case .unknownKeyID: return "This iPhone's key is not paired with the car."
        case .inactiveKey: return "This iPhone's key has been disabled in the car."
        case .insufficientPrivileges: return "The car refused: this key's role or the car's current state does not allow it."
        case .remoteAccessDisabled: return "Mobile access is disabled on the car."
        case .wrongPersonalization: return "The saved VIN does not match this car."
        case .internalError: return "The car reported an internal error (it may still be waking up)."
        default: return "The car rejected the request (protocol fault \(rawValue))."
        }
    }
}

struct MessageStatus: Equatable, Sendable {
    var operationStatus: UInt32 = 0     // OPERATIONSTATUS_OK / WAIT / ERROR
    var faultRaw: UInt32 = 0

    var fault: MessageFault? { MessageFault(rawValue: faultRaw) }

    init(operationStatus: UInt32 = 0, faultRaw: UInt32 = 0) {
        self.operationStatus = operationStatus
        self.faultRaw = faultRaw
    }

    init(_ f: ProtoFields) {
        operationStatus = f.uint32(1)
        faultRaw = f.uint32(2)
    }

    func encoded() -> Data {
        var w = ProtoWriter()
        w.enumValue(1, Int32(bitPattern: operationStatus))
        w.enumValue(2, Int32(bitPattern: faultRaw))
        return w.data
    }
}

// MARK: - Signatures

enum SignatureType: UInt8 {
    case aesGCM = 0
    case aesGCMPersonalized = 5
    case hmac = 6
    case hmacPersonalized = 8
    case aesGCMResponse = 9
    case aesGCMDetached = 10
}

struct AESGCMPersonalizedSignature: Equatable, Sendable {
    var epoch: Data
    var nonce: Data
    var counter: UInt32
    var expiresAt: UInt32
    var tag: Data

    func encoded() -> Data {
        var w = ProtoWriter()
        w.bytes(1, epoch)
        w.bytes(2, nonce)
        w.uint32(3, counter)
        w.fixed32(4, expiresAt)
        w.bytes(5, tag)
        return w.data
    }

    init(epoch: Data, nonce: Data, counter: UInt32, expiresAt: UInt32, tag: Data) {
        self.epoch = epoch; self.nonce = nonce; self.counter = counter
        self.expiresAt = expiresAt; self.tag = tag
    }

    init(_ f: ProtoFields) {
        epoch = f.bytes(1) ?? Data()
        nonce = f.bytes(2) ?? Data()
        counter = f.uint32(3)
        expiresAt = f.fixed32(4) ?? 0
        tag = f.bytes(5) ?? Data()
    }
}

struct AESGCMResponseSignature: Equatable, Sendable {
    var nonce: Data
    var counter: UInt32
    var tag: Data

    func encoded() -> Data {
        var w = ProtoWriter()
        w.bytes(1, nonce)
        w.uint32(2, counter)
        w.bytes(3, tag)
        return w.data
    }

    init(nonce: Data, counter: UInt32, tag: Data) {
        self.nonce = nonce; self.counter = counter; self.tag = tag
    }

    init(_ f: ProtoFields) {
        nonce = f.bytes(1) ?? Data()
        counter = f.uint32(2)
        tag = f.bytes(3) ?? Data()
    }
}

struct SignatureData: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case aesGCMPersonalized(AESGCMPersonalizedSignature)   // field 5
        case sessionInfoTag(Data)                              // field 6 (HMAC_Signature_Data.tag)
        case aesGCMResponse(AESGCMResponseSignature)           // field 9
        case other(Int)
    }

    var signerPublicKey: Data?     // signer_identity (1) -> KeyIdentity.public_key (1)
    var kind: Kind?

    init(signerPublicKey: Data? = nil, kind: Kind?) {
        self.signerPublicKey = signerPublicKey
        self.kind = kind
    }

    func encoded() -> Data {
        var w = ProtoWriter()
        if let key = signerPublicKey {
            var identity = ProtoWriter()
            identity.bytes(1, key, force: true)
            w.message(1, identity.data)
        }
        switch kind {
        case .aesGCMPersonalized(let s)?: w.message(5, s.encoded())
        case .sessionInfoTag(let tag)?:
            var h = ProtoWriter(); h.bytes(1, tag)
            w.message(6, h.data)
        case .aesGCMResponse(let r)?: w.message(9, r.encoded())
        case .other?, nil: break
        }
        return w.data
    }

    init(_ f: ProtoFields) throws {
        if let identity = try f.message(1) { signerPublicKey = identity.bytes(1) }
        switch f.oneofCase([5, 6, 8, 9, 10]) {
        case 5: kind = .aesGCMPersonalized(AESGCMPersonalizedSignature(try f.message(5)!))
        case 6: kind = .sessionInfoTag(try f.message(6)!.bytes(1) ?? Data())
        case 9: kind = .aesGCMResponse(AESGCMResponseSignature(try f.message(9)!))
        case let other?: kind = .other(other)
        case nil: kind = nil
        }
    }
}

/// Signatures.SessionInfo — the vehicle's handshake response.
struct SessionInfo: Equatable, Sendable {
    enum Status: UInt32 { case ok = 0, keyNotOnWhitelist = 1 }

    var counter: UInt32
    var publicKey: Data
    var epoch: Data
    var clockTime: UInt32
    var statusRaw: UInt32
    var handle: UInt32
    var flags: UInt32

    var status: Status? { Status(rawValue: statusRaw) }

    init(_ raw: Data) throws {
        let f = try ProtoFields(raw)
        counter = f.uint32(1)
        publicKey = f.bytes(2) ?? Data()
        epoch = f.bytes(3) ?? Data()
        clockTime = f.fixed32(4) ?? 0
        statusRaw = f.uint32(5)
        handle = f.uint32(6)
        flags = f.uint32(7)
    }

    /// Used only by tests and the in-process simulated vehicle.
    init(counter: UInt32, publicKey: Data, epoch: Data, clockTime: UInt32, status: Status = .ok) {
        self.counter = counter; self.publicKey = publicKey; self.epoch = epoch
        self.clockTime = clockTime; self.statusRaw = status.rawValue; handle = 0; flags = 0
    }

    func encoded() -> Data {
        var w = ProtoWriter()
        w.uint32(1, counter)
        w.bytes(2, publicKey)
        w.bytes(3, epoch)
        w.fixed32(4, clockTime)
        w.enumValue(5, Int32(bitPattern: statusRaw))
        w.uint32(6, handle)
        w.uint32(7, flags)
        return w.data
    }
}

// MARK: - RoutableMessage

struct RoutableMessage: Equatable, Sendable {
    enum Payload: Equatable, Sendable {
        case protobuf(Data)                      // 10
        case sessionInfoRequest(publicKey: Data, challenge: Data)  // 14
        case sessionInfo(Data)                   // 15
    }

    /// `1 << FLAG_ENCRYPT_RESPONSE`, which vehicle-command sets on every request.
    static let flagEncryptResponse: UInt32 = 1 << 1

    var to: Destination?
    var from: Destination?
    var payload: Payload?
    var signatureData: SignatureData?
    var status: MessageStatus?
    var requestUUID = Data()
    var uuid = Data()
    var flags: UInt32 = 0

    init(to: Destination? = nil, from: Destination? = nil, payload: Payload? = nil,
         signatureData: SignatureData? = nil, status: MessageStatus? = nil,
         requestUUID: Data = Data(), uuid: Data = Data(), flags: UInt32 = 0) {
        self.to = to; self.from = from; self.payload = payload
        self.signatureData = signatureData; self.status = status
        self.requestUUID = requestUUID; self.uuid = uuid; self.flags = flags
    }

    func encoded() -> Data {
        var w = ProtoWriter()
        if let to { w.message(6, to.encoded()) }
        if let from { w.message(7, from.encoded()) }
        switch payload {
        case .protobuf(let p)?: w.bytes(10, p, force: true)
        case .sessionInfoRequest(let key, let challenge)?:
            var r = ProtoWriter()
            r.bytes(1, key)
            r.bytes(2, challenge)
            w.message(14, r.data)
        case .sessionInfo(let s)?: w.bytes(15, s, force: true)
        case nil: break
        }
        if let status { w.message(12, status.encoded()) }
        if let signatureData { w.message(13, signatureData.encoded()) }
        w.bytes(50, requestUUID)
        w.bytes(51, uuid)
        w.uint32(52, flags)
        return w.data
    }

    init(decoding raw: Data) throws {
        let f = try ProtoFields(raw)
        if let d = try f.message(6) { to = Destination(d) }
        if let d = try f.message(7) { from = Destination(d) }
        switch f.oneofCase([10, 14, 15]) {
        case 10: payload = .protobuf(f.bytes(10) ?? Data())
        case 14:
            let r = try f.message(14)!
            payload = .sessionInfoRequest(publicKey: r.bytes(1) ?? Data(), challenge: r.bytes(2) ?? Data())
        case 15: payload = .sessionInfo(f.bytes(15) ?? Data())
        default: payload = nil
        }
        if let s = try f.message(12) { status = MessageStatus(s) }
        if let s = try f.message(13) { signatureData = try SignatureData(s) }
        requestUUID = f.bytes(50) ?? Data()
        uuid = f.bytes(51) ?? Data()
        flags = f.uint32(52)
    }

    var protobufPayload: Data? {
        if case .protobuf(let p)? = payload { return p }
        return nil
    }
}
