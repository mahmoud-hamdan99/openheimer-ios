import CryptoKit
import Foundation

/// Signatures.Tag values used in authenticated metadata (signatures.proto).
enum MetadataTag: UInt8 {
    case signatureType = 0
    case domain = 1
    case personalization = 2
    case epoch = 3
    case expiresAt = 4
    case counter = 5
    case challenge = 6
    case flags = 7
    case requestHash = 8
    case fault = 9
    case end = 255
}

enum MetadataError: Error, Equatable {
    case outOfOrder
    case fieldTooLong
}

/// Tag-length-value metadata serialization (protocol.md "Metadata serialization";
/// vehicle-command internal/authentication/metadata.go). Items must be added in ascending tag
/// order; empty values are skipped exactly like the Go implementation skips nil values.
struct Metadata {
    private(set) var bytes = Data()
    private var lastTag: UInt8 = 0

    mutating func add(_ tag: MetadataTag, _ value: Data) throws {
        guard tag.rawValue >= lastTag else { throw MetadataError.outOfOrder }
        guard !value.isEmpty else { return }
        guard value.count <= 255 else { throw MetadataError.fieldTooLong }
        lastTag = tag.rawValue
        bytes.append(tag.rawValue)
        bytes.append(UInt8(value.count))
        bytes.append(value)
    }

    mutating func add(_ tag: MetadataTag, uint32 value: UInt32) throws {
        try add(tag, value.bigEndianData)
    }

    mutating func add(_ tag: MetadataTag, byte value: UInt8) throws {
        try add(tag, Data([value]))
    }

    /// The serialized metadata with the terminating `0xFF`.
    var terminated: Data {
        var d = bytes
        d.append(MetadataTag.end.rawValue)
        return d
    }

    /// SHA256(metadata || 0xFF): the AES-GCM associated data.
    var checksum: Data { Data(SHA256.hash(data: terminated)) }
}

enum SessionCryptoError: Error, Equatable {
    case invalidNonceLength
    case authenticationFailed
    case invalidSessionInfoTag
}

/// The symmetric state shared with one vehicle domain after ECDH.
struct SessionKey: Sendable {
    /// K = SHA1(BIG_ENDIAN(Sx, 32))[:16]   (protocol.md "Key Agreement")
    let key: SymmetricKey

    init(sharedSecretX: Data) {
        precondition(sharedSecretX.count == 32, "P-256 shared secret must be 32 bytes")
        let digest = Data(Insecure.SHA1.hash(data: sharedSecretX))
        key = SymmetricKey(data: digest.prefix(16))
    }

    init(rawKey: Data) {
        key = SymmetricKey(data: rawKey)
    }

    var rawKeyForTesting: Data { key.withUnsafeBytes { Data($0) } }

    /// SESSION_INFO_KEY = HMAC-SHA256(K, "session info")
    var sessionInfoKey: SymmetricKey {
        let mac = HMAC<SHA256>.authenticationCode(for: Data("session info".utf8), using: key)
        return SymmetricKey(data: Data(mac))
    }

    /// HMAC-SHA256(SESSION_INFO_KEY, TLV(SIG_TYPE=HMAC) || TLV(VIN) || TLV(CHALLENGE) || 0xFF || session_info)
    func sessionInfoTag(vin: Data, challenge: Data, encodedSessionInfo: Data) throws -> Data {
        var meta = Metadata()
        try meta.add(.signatureType, byte: SignatureType.hmac.rawValue)
        try meta.add(.personalization, vin)
        try meta.add(.challenge, challenge)
        var message = meta.terminated
        message.append(encodedSessionInfo)
        return Data(HMAC<SHA256>.authenticationCode(for: message, using: sessionInfoKey))
    }

    /// Constant-time verification of the vehicle's session-info tag.
    func verifySessionInfo(vin: Data, challenge: Data, encodedSessionInfo: Data, tag: Data) throws {
        var meta = Metadata()
        try meta.add(.signatureType, byte: SignatureType.hmac.rawValue)
        try meta.add(.personalization, vin)
        try meta.add(.challenge, challenge)
        var message = meta.terminated
        message.append(encodedSessionInfo)
        guard HMAC<SHA256>.isValidAuthenticationCode(tag, authenticating: message, using: sessionInfoKey) else {
            throw SessionCryptoError.invalidSessionInfoTag
        }
    }

    /// AES-128-GCM with AAD = SHA256(metadata). `nonce` is random unless supplied (tests only).
    func seal(_ plaintext: Data, associatedData: Data, nonce: Data? = nil) throws
        -> (nonce: Data, ciphertext: Data, tag: Data)
    {
        let n = try nonce.map { try AES.GCM.Nonce(data: $0) } ?? AES.GCM.Nonce()
        let box = try AES.GCM.seal(plaintext, using: key, nonce: n, authenticating: associatedData)
        return (Data(n), box.ciphertext, box.tag)
    }

    func open(ciphertext: Data, nonce: Data, tag: Data, associatedData: Data) throws -> Data {
        guard nonce.count == 12 else { throw SessionCryptoError.invalidNonceLength }
        do {
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce), ciphertext: ciphertext, tag: tag)
            return try AES.GCM.open(box, using: key, authenticating: associatedData)
        } catch {
            throw SessionCryptoError.authenticationFailed
        }
    }
}

/// Anti-replay sliding window for response counters (internal/authentication/window.go).
struct SlidingWindow {
    static let size: UInt32 = 32
    private var history: UInt64 = 0
    private var counter: UInt32 = 0
    private var used = false

    /// Returns true if `newCounter` has provably never been seen before, and records it.
    mutating func accept(_ newCounter: UInt32) -> Bool {
        if !used {
            used = true
            counter = newCounter
            return true
        }
        if newCounter == counter { return false }
        if newCounter < counter {
            let age = counter - newCounter
            if age > Self.size { return false }
            if (history >> UInt64(age - 1)) & 1 == 1 { return false }
            history |= (1 << UInt64(age - 1))
            return true
        }
        let shift = newCounter - counter
        history = shift >= 64 ? 0 : history << UInt64(shift)
        if shift - 1 < 64 { history |= UInt64(1) << UInt64(shift - 1) }
        counter = newCounter
        return true
    }
}

extension UInt32 {
    var bigEndianData: Data {
        var be = bigEndian
        return withUnsafeBytes(of: &be) { Data($0) }
    }
}

extension Data {
    init?(hex: String) {
        let chars = Array(hex.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var out = Data(capacity: chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let hi = Self.nibble(chars[i]), let lo = Self.nibble(chars[i + 1]) else { return nil }
            out.append(hi << 4 | lo)
            i += 2
        }
        self = out
    }

    private static func nibble(_ c: UInt8) -> UInt8? {
        switch c {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return c - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return c - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return c - UInt8(ascii: "A") + 10
        default: return nil
        }
    }

    var hex: String { map { String(format: "%02x", $0) }.joined() }

    static func random(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        var generator = SystemRandomNumberGenerator()
        for i in 0..<count { bytes[i] = generator.next() }
        return Data(bytes)
    }
}
