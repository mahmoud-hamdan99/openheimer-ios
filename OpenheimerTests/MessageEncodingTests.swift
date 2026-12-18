import XCTest
@testable import Openheimer

final class MessageEncodingTests: XCTestCase {
    // MARK: Door commands — the most safety-relevant bytes in the app

    func testOpenDoorRequestEncodesExactlyOneDoorField() throws {
        let expected: [VCSEC.ClosureField: String] = [
            .frontDriverDoor: "22020803",
            .frontPassengerDoor: "22021003",
            .rearDriverDoor: "22021803",
            .rearPassengerDoor: "22022003",
        ]
        for (field, hex) in expected {
            let encoded = VCSEC.openDoorRequest(field)
            XCTAssertEqual(encoded.hex, hex, "\(field)")

            // Decode independently: UnsignedMessage has only closureMoveRequest (4) ...
            let unsigned = try ProtoFields(encoded)
            XCTAssertEqual(unsigned.entries.map { $0.field }, [4])
            // ... and ClosureMoveRequest has exactly one field: this door, set to OPEN (3).
            let closure = try XCTUnwrap(unsigned.message(4))
            XCTAssertEqual(closure.entries.count, 1)
            XCTAssertEqual(closure.entries.first?.field, field.rawValue)
            XCTAssertEqual(closure.varint(field.rawValue), 3)
            // Never trunk (5), frunk (6), charge port (7) or tonneau (8).
            for forbidden in 5...8 { XCTAssertFalse(closure.has(forbidden)) }
        }
    }

    func testOnlyDoorClosuresAreAddressable() {
        XCTAssertEqual(Set(VCSEC.ClosureField.allCases.map(\.rawValue)), [1, 2, 3, 4])
    }

    func testStatusAndWakeEncoding() {
        XCTAssertEqual(VCSEC.getStatusRequest().hex, "0a00")
        XCTAssertEqual(VCSEC.rkeAction(.wakeVehicle).hex, "101e")
    }

    func testAddKeyRequestStructure() throws {
        let key = Data([0x04] + Array(repeating: UInt8(0xAB), count: 64))
        let envelope = try ProtoFields(VCSEC.addKeyRequest(publicKey: key, role: .driver, formFactor: .iosDevice))
        let signed = try XCTUnwrap(envelope.message(1))
        XCTAssertEqual(signed.varint(3), 2)                            // SIGNATURE_TYPE_PRESENT_KEY
        let unsigned = try ProtoFields(try XCTUnwrap(signed.bytes(2)))
        let whitelist = try XCTUnwrap(unsigned.message(16))
        let permission = try XCTUnwrap(whitelist.message(5))           // addKeyToWhitelistAndAddPermissions
        XCTAssertEqual(try permission.message(1)?.bytes(1), key)       // PublicKey.PublicKeyRaw
        XCTAssertEqual(permission.varint(4), 3)                        // ROLE_DRIVER
        XCTAssertEqual(try whitelist.message(6)?.varint(1), 6)         // KEY_FORM_FACTOR_IOS_DEVICE
    }

    // MARK: Routable message round trip

    func testRoutableMessageRoundTrip() throws {
        let original = RoutableMessage(
            to: .domain(Domain.vehicleSecurity.rawValue),
            from: .routingAddress(Data(repeating: 7, count: 16)),
            payload: .protobuf(Data([1, 2, 3])),
            signatureData: SignatureData(signerPublicKey: Data([4, 5]), kind: .aesGCMPersonalized(
                AESGCMPersonalizedSignature(epoch: Data(repeating: 9, count: 16), nonce: Data(repeating: 1, count: 12),
                                            counter: 42, expiresAt: 1234, tag: Data(repeating: 2, count: 16)))),
            uuid: Data(repeating: 3, count: 16),
            flags: 2)
        let decoded = try RoutableMessage(decoding: original.encoded())
        XCTAssertEqual(decoded, original)
    }

    func testBroadcastDomainIsStillEncoded() throws {
        // Destination.domain is a oneof member: 0 must still be written.
        let m = RoutableMessage(to: .domain(0))
        XCTAssertEqual(try RoutableMessage(decoding: m.encoded()).to, .domain(0))
    }

    func testSessionInfoRequestEncoding() throws {
        let m = RoutableMessage(to: .domain(2), payload: .sessionInfoRequest(publicKey: Data([4, 1]), challenge: Data()))
        // to_destination{domain:2} = 32 02 08 02 ; session_info_request{public_key} = 72 04 0a 02 04 01
        XCTAssertEqual(m.encoded().hex, "32020802" + "72040a020401")
    }

    // MARK: FromVCSEC decoding

    func testFromVCSECDecoding() throws {
        XCTAssertEqual(try VCSEC.FromVCSEC(decoding: Data()), .empty)

        // vehicleStatus{closureStatuses{frontPassengerDoor: OPEN, rearDriverDoor: AJAR}, lock: LOCKED, sleep: AWAKE}
        var closures = ProtoWriter()
        closures.enumValue(2, 1)
        closures.enumValue(3, 2)
        var status = ProtoWriter()
        status.message(1, closures.data)
        status.enumValue(2, 1)
        status.enumValue(3, 1)
        var from = ProtoWriter()
        from.message(1, status.data)
        guard case .vehicleStatus(let vs) = try VCSEC.FromVCSEC(decoding: from.data) else { return XCTFail() }
        XCTAssertEqual(vs.closures.state(of: .frontDriverDoor), .closed)
        XCTAssertEqual(vs.closures.state(of: .frontPassengerDoor), .open)
        XCTAssertEqual(vs.closures.state(of: .rearDriverDoor), .ajar)
        XCTAssertEqual(vs.lockState, .locked)
        XCTAssertEqual(vs.sleepStatus, .awake)

        var nominal = ProtoWriter()
        var err = ProtoWriter(); err.enumValue(1, 5)
        nominal.message(46, err.data)
        XCTAssertEqual(try VCSEC.FromVCSEC(decoding: nominal.data), .nominalError(.vehicleNotInPark, raw: 5))

        var wait = ProtoWriter()
        var cs = ProtoWriter(); cs.enumValue(1, 1)
        wait.message(4, cs.data)
        guard case .commandStatus(let c) = try VCSEC.FromVCSEC(decoding: wait.data) else { return XCTFail() }
        XCTAssertEqual(c.operationStatus, 1)
    }

    func testDriveStateParsing() throws {
        func response(shift: Int?, speed: UInt32? = nil, failed: Bool = false) -> Data {
            var drive = ProtoWriter()
            if let shift { var s = ProtoWriter(); s.message(shift, Data()); drive.message(1, s.data) }
            if let speed { drive.uint32(102, speed, force: true) }
            var vehicleData = ProtoWriter(); vehicleData.message(5, drive.data)
            var r = ProtoWriter()
            if failed {
                var reason = ProtoWriter(); reason.bytes(1, Data("nope".utf8))
                var st = ProtoWriter(); st.enumValue(1, 1); st.message(2, reason.data)
                r.message(1, st.data)
            }
            r.message(2, vehicleData.data)
            return r.data
        }
        XCTAssertEqual(try CarServer.parseDriveState(response(shift: 2)).shiftState, .park)
        XCTAssertEqual(try CarServer.parseDriveState(response(shift: 5, speed: 30)).speed, 30)
        XCTAssertEqual(try CarServer.parseDriveState(response(shift: 1)).shiftState, .invalid)
        XCTAssertNil(try CarServer.parseDriveState(response(shift: nil)).shiftState)
        XCTAssertThrowsError(try CarServer.parseDriveState(response(shift: 2, failed: true)))
    }

    func testProtoReaderRejectsTruncatedInput() {
        XCTAssertThrowsError(try ProtoFields(Data([0x0a, 0x05, 0x01])))   // length 5, only 1 byte
        XCTAssertThrowsError(try ProtoFields(Data([0x08, 0x80])))         // unterminated varint
    }
}
