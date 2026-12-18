import CryptoKit
import XCTest
@testable import Openheimer

/// Test vectors copied verbatim from teslamotors/vehicle-command pkg/protocol/protocol.md.
/// These anchor Openheimer's independent Swift implementation to Tesla's specification.
final class ProtocolVectorTests: XCTestCase {
    // protocol.md "Test keys" — published test keys, never used for a real vehicle.
    static let clientPrivate = Data(hex: "2538CDC29A97C19C1E99A637D6CF4F8C970C118B56EDE1E6323E6D162C4B30DB")!
    static let clientPublic = Data(hex: "04b2b6bc68c2da0665ce656815594996c62394edd8bea905fe781a754fe6a845a714330902f225e9269d466e05b349981fda9d85cc23c6fb444aa73b629105dc6e")!
    static let vehiclePrivate = Data(hex: "344EE5B466A7CF1EEB12B6F50331DB2E5EC5834EF5F4BEFCFD8CBE55C2528D70")!
    static let vehiclePublic = Data(hex: "04c7a1f47138486aa4729971494878d33b1a24e39571f748a6e16c5955b3d877d3a6aaa0e955166474af5d32c410f439a2234137ad1bb085fd4e8813c958f11d97")!
    static let sessionKey = Data(hex: "1b2fce19967b79db696f909cff89ea9a")!
    static let vin = "5YJ30123456789ABC"
    static let requestUUID = Data(hex: "1588d5a30eabc6f8fc9a951b11f6fd11")!
    static let sessionInfo = Data(hex: "0806124104c7a1f47138486aa4729971494878d33b1a24e39571f748a6e16c5955b3d877d3a6aaa0e955166474af5d32c410f439a2234137ad1bb085fd4e8813c958f11d971a104c463f9cc0d3d26906e982ed224adde6255a0a0000")!
    static let sessionInfoTag = Data(hex: "996c1fe38331be138f8039c194b14db2198846ed7d8251e6749284d7b32ea002")!
    static let epoch = Data(hex: "4c463f9cc0d3d26906e982ed224adde6")!

    static func clientKey() throws -> SoftwareVehicleKey {
        SoftwareVehicleKey(try P256.KeyAgreement.PrivateKey(rawRepresentation: clientPrivate))
    }

    func testTestKeysMatchPublishedPublicKeys() throws {
        XCTAssertEqual(try Self.clientKey().publicKeyX963, Self.clientPublic)
        let vehicle = try P256.KeyAgreement.PrivateKey(rawRepresentation: Self.vehiclePrivate)
        XCTAssertEqual(vehicle.publicKey.x963Representation, Self.vehiclePublic)
    }

    func testKeyAgreementDerivesPublishedSessionKey() throws {
        let shared = try Self.clientKey().sharedSecretX(withVehiclePublicKey: Self.vehiclePublic)
        XCTAssertEqual(shared.count, 32)
        XCTAssertEqual(SessionKey(sharedSecretX: shared).rawKeyForTesting, Self.sessionKey)
    }

    func testSessionInfoKeyVector() {
        let key = SessionKey(rawKey: Self.sessionKey).sessionInfoKey
        XCTAssertEqual(key.withUnsafeBytes { Data($0) }.hex,
                       "fceb679ee7bca756fcd441bf238bf2f338629b41d9eb9c67be1b32c9672ce300")
    }

    func testSessionInfoDecodesPublishedFields() throws {
        let info = try SessionInfo(Self.sessionInfo)
        XCTAssertEqual(info.counter, 6)
        XCTAssertEqual(info.publicKey, Self.vehiclePublic)
        XCTAssertEqual(info.epoch, Self.epoch)
        XCTAssertEqual(info.clockTime, 2650)
        XCTAssertEqual(info.status, .ok)
    }

    func testSessionInfoMetadataVector() throws {
        var meta = Metadata()
        try meta.add(.signatureType, byte: SignatureType.hmac.rawValue)
        try meta.add(.personalization, Data(Self.vin.utf8))
        try meta.add(.challenge, Self.requestUUID)
        XCTAssertEqual(meta.terminated.hex,
                       "000106021135594a333031323334353637383941424306101588d5a30eabc6f8fc9a951b11f6fd11ff")
    }

    func testSessionInfoTagVector() throws {
        let tag = try SessionKey(rawKey: Self.sessionKey).sessionInfoTag(
            vin: Data(Self.vin.utf8), challenge: Self.requestUUID, encodedSessionInfo: Self.sessionInfo)
        XCTAssertEqual(tag, Self.sessionInfoTag)
    }

    func testDomainSessionAcceptsAuthenticHandshake() throws {
        let session = try DomainSession(domain: .infotainment, vin: Self.vin, key: Self.clientKey(),
                                        encodedSessionInfo: Self.sessionInfo, tag: Self.sessionInfoTag,
                                        challenge: Self.requestUUID)
        XCTAssertEqual(session.counter, 6)
        XCTAssertEqual(session.epoch, Self.epoch)
    }

    func testDomainSessionRejectsTamperedHandshake() throws {
        var badTag = Self.sessionInfoTag
        badTag[badTag.startIndex] ^= 0x01
        XCTAssertThrowsError(try DomainSession(domain: .infotainment, vin: Self.vin, key: Self.clientKey(),
                                               encodedSessionInfo: Self.sessionInfo, tag: badTag,
                                               challenge: Self.requestUUID)) {
            XCTAssertEqual($0 as? DomainSessionError, .sessionInfoAuthenticationFailed)
        }
        // Wrong VIN (personalization) must also fail.
        XCTAssertThrowsError(try DomainSession(domain: .infotainment, vin: "5YJ30123456789ABD", key: Self.clientKey(),
                                               encodedSessionInfo: Self.sessionInfo, tag: Self.sessionInfoTag,
                                               challenge: Self.requestUUID))
        // Wrong challenge must also fail.
        XCTAssertThrowsError(try DomainSession(domain: .infotainment, vin: Self.vin, key: Self.clientKey(),
                                               encodedSessionInfo: Self.sessionInfo, tag: Self.sessionInfoTag,
                                               challenge: Data(repeating: 0, count: 16)))
    }

    func testMetadataSerializationExamples() throws {
        var vin = Metadata()
        try vin.add(.personalization, Data("abc".utf8))
        try vin.add(.counter, uint32: 100)
        XCTAssertEqual(vin.terminated.hex, "0203616263050400000064ff")

        var outOfOrder = Metadata()
        try outOfOrder.add(.counter, uint32: 1)
        XCTAssertThrowsError(try outOfOrder.add(.personalization, Data("abc".utf8)))
    }

    func testCommandMetadataVector() throws {
        var meta = Metadata()
        try meta.add(.signatureType, byte: SignatureType.aesGCMPersonalized.rawValue)
        try meta.add(.domain, byte: UInt8(Domain.infotainment.rawValue))
        try meta.add(.personalization, Data(Self.vin.utf8))
        try meta.add(.epoch, Self.epoch)
        try meta.add(.expiresAt, uint32: 2655)
        try meta.add(.counter, uint32: 7)
        try meta.add(.flags, uint32: 2)
        XCTAssertEqual(meta.terminated.hex,
                       "000105010103021135594a333031323334353637383941424303104c463f9cc0d3d26906e982ed224adde6040400000a5f050400000007070400000002ff")
    }

    /// The doc's AES-GCM example is deterministic once its printed nonce is fixed.
    func testAESGCMVector() throws {
        let metadata = Data(hex: "000105010103021135594a333031323334353637383941424303104c463f9cc0d3d26906e982ed224adde6040400000a5f050400000007070400000002ff")!
        let aad = Data(SHA256.hash(data: metadata))
        let sealed = try SessionKey(rawKey: Self.sessionKey).seal(
            Data(hex: "120452020801")!, associatedData: aad, nonce: Data(hex: "dbf79447fa156674dae1caed")!)
        XCTAssertEqual(sealed.ciphertext.hex, "38038e8c0f2e")
        XCTAssertEqual(sealed.tag.hex, "c228e0ff64991481db3a7bbc133696c5")
    }

    /// End-to-end: a DomainSession built from the handshake vector seals the doc's HVAC command
    /// into exactly the documented signature data.
    func testDomainSessionSealMatchesDocumentedCommand() throws {
        let received = Date(timeIntervalSince1970: 1_000_000)
        var session = try DomainSession(domain: .infotainment, vin: Self.vin, key: Self.clientKey(),
                                        encodedSessionInfo: Self.sessionInfo, tag: Self.sessionInfoTag,
                                        challenge: Self.requestUUID, receivedAt: received)
        let sealed = try session.seal(Data(hex: "120452020801")!,
                                      routingAddress: Data(hex: "2c907bd76c640d360b3027dc7404efde")!,
                                      uuid: Data(hex: "58406580528b6a5301391800b4fe9b99")!,
                                      now: received,
                                      nonceForTesting: Data(hex: "dbf79447fa156674dae1caed")!)
        XCTAssertEqual(sealed.counter, 7)
        XCTAssertEqual(sealed.message.flags, 2)
        XCTAssertEqual(sealed.message.protobufPayload?.hex, "38038e8c0f2e")
        guard case .aesGCMPersonalized(let sig)? = sealed.message.signatureData?.kind else {
            return XCTFail("missing AES-GCM signature data")
        }
        XCTAssertEqual(sig.epoch, Self.epoch)
        XCTAssertEqual(sig.counter, 7)
        XCTAssertEqual(sig.expiresAt, 2655)
        XCTAssertEqual(sig.tag.hex, "c228e0ff64991481db3a7bbc133696c5")
        XCTAssertEqual(sealed.message.signatureData?.signerPublicKey, Self.clientPublic)
        XCTAssertEqual(sealed.requestHash.hex, "05c228e0ff64991481db3a7bbc133696c5")

        // Counters strictly increase.
        let next = try session.seal(Data([0x01]), routingAddress: Data(count: 16), uuid: Data(count: 16), now: received)
        XCTAssertEqual(next.counter, 8)
    }

    func testBLELocalNameVector() {
        XCTAssertEqual(VIN.bleLocalName("5YJS0000000000000"), "S1a87a5a75f3df858C")
    }

    func testGetDriveStateActionEncoding() {
        // Action{vehicleAction(2){getVehicleData(1){getDriveState(4){}}}}
        XCTAssertEqual(CarServer.getDriveStateRequest().hex, "12040a022200")
    }
}
