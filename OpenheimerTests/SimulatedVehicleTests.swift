import CryptoKit
import XCTest
@testable import Openheimer

/// A minimal in-memory vehicle implementing the *verifier* side of the protocol, used to drive
/// the real VehicleLink + DoorCommandService stack end to end. It uses the published test vehicle
/// key from protocol.md. (The crypto it shares with the client is independently pinned to Tesla's
/// published vectors in ProtocolVectorTests.)
final class SimulatedVehicle: @unchecked Sendable {
    let vin: String
    let privateKey = try! P256.KeyAgreement.PrivateKey(rawRepresentation: ProtocolVectorTests.vehiclePrivate)
    var whitelisted: Set<Data> = []
    let epoch = Data(repeating: 0x42, count: 16)
    var sessionCounter: UInt32 = 6
    var clock: UInt32 = 1000
    var closures: [VCSEC.ClosureField: VCSEC.ClosureState] = [:]
    var shift = CarServer.ShiftState.park
    var tamperResponses = false
    var dropCommandResponses = false
    private(set) var receivedClosureFields: [VCSEC.ClosureField] = []
    private var lastCounter: [Domain: UInt32] = [:]
    private var responseCounter: UInt32 = 0
    private let lock = NSLock()

    init(vin: String) { self.vin = vin }

    private func sessionKey(for clientPublic: Data) throws -> SessionKey {
        let client = try P256.KeyAgreement.PublicKey(x963Representation: clientPublic)
        let secret = try privateKey.sharedSecretFromKeyAgreement(with: client)
        return SessionKey(sharedSecretX: secret.withUnsafeBytes { Data($0) })
    }

    func handle(_ raw: Data) -> [Data] {
        lock.lock(); defer { lock.unlock() }
        guard let msg = try? RoutableMessage(decoding: raw),
              let domain = msg.to?.domain, let from = msg.from else { return [] }
        func fault(_ code: MessageFault) -> [Data] {
            [RoutableMessage(to: from, from: .domain(domain.rawValue),
                             status: MessageStatus(operationStatus: 2, faultRaw: code.rawValue),
                             requestUUID: msg.uuid).encoded()]
        }

        switch msg.payload {
        case .sessionInfoRequest(let pub, _)?:
            let info = SessionInfo(counter: sessionCounter, publicKey: privateKey.publicKey.x963Representation,
                                   epoch: epoch, clockTime: clock,
                                   status: whitelisted.contains(pub) ? .ok : .keyNotOnWhitelist).encoded()
            guard let key = try? sessionKey(for: pub),
                  let tag = try? key.sessionInfoTag(vin: Data(vin.utf8), challenge: msg.uuid, encodedSessionInfo: info)
            else { return [] }
            return [RoutableMessage(to: from, from: .domain(domain.rawValue), payload: .sessionInfo(info),
                                    signatureData: SignatureData(kind: .sessionInfoTag(tag)),
                                    requestUUID: msg.uuid).encoded()]

        case .protobuf(let body)?:
            guard case .aesGCMPersonalized(let sig)? = msg.signatureData?.kind,
                  let pub = msg.signatureData?.signerPublicKey else {
                // Unauthenticated request: only VCSEC GET_STATUS is supported.
                guard domain == .vehicleSecurity, body == VCSEC.getStatusRequest() else { return [] }
                return [RoutableMessage(to: from, from: .domain(domain.rawValue),
                                        payload: .protobuf(statusMessage()), requestUUID: msg.uuid).encoded()]
            }
            guard whitelisted.contains(pub), let key = try? sessionKey(for: pub) else { return fault(.unknownKeyID) }
            var meta = Metadata()
            try? meta.add(.signatureType, byte: SignatureType.aesGCMPersonalized.rawValue)
            try? meta.add(.domain, byte: UInt8(domain.rawValue))
            try? meta.add(.personalization, Data(vin.utf8))
            try? meta.add(.epoch, sig.epoch)
            try? meta.add(.expiresAt, uint32: sig.expiresAt)
            try? meta.add(.counter, uint32: sig.counter)
            if msg.flags > 0 { try? meta.add(.flags, uint32: msg.flags) }
            guard let plaintext = try? key.open(ciphertext: body, nonce: sig.nonce, tag: sig.tag,
                                                associatedData: meta.checksum) else { return fault(.invalidSignature) }
            guard sig.counter > (lastCounter[domain] ?? sessionCounter) else { return fault(.invalidTokenOrCounter) }
            guard sig.expiresAt > clock, sig.expiresAt <= clock + 30 else { return fault(.timeExpired) }
            lastCounter[domain] = sig.counter

            let reply = domain == .vehicleSecurity ? executeVCSEC(plaintext) : executeCarServer()
            if dropCommandResponses && domain == .vehicleSecurity { return [] }

            responseCounter += 1
            var requestHash = Data([SignatureType.aesGCMPersonalized.rawValue]); requestHash.append(sig.tag)
            var rmeta = Metadata()
            try? rmeta.add(.signatureType, byte: SignatureType.aesGCMResponse.rawValue)
            try? rmeta.add(.domain, byte: UInt8(domain.rawValue))
            try? rmeta.add(.personalization, Data(vin.utf8))
            try? rmeta.add(.counter, uint32: responseCounter)
            try? rmeta.add(.flags, uint32: 0)
            try? rmeta.add(.requestHash, requestHash)
            try? rmeta.add(.fault, uint32: 0)
            guard let sealed = try? key.seal(reply, associatedData: rmeta.checksum) else { return [] }
            var tag = sealed.tag
            if tamperResponses { tag[tag.startIndex] ^= 0xFF }
            return [RoutableMessage(to: from, from: .domain(domain.rawValue), payload: .protobuf(sealed.ciphertext),
                                    signatureData: SignatureData(kind: .aesGCMResponse(
                                        AESGCMResponseSignature(nonce: sealed.nonce, counter: responseCounter, tag: tag))),
                                    requestUUID: msg.uuid).encoded()]
        default:
            return []
        }
    }

    private func executeVCSEC(_ plaintext: Data) -> Data {
        if let closure = try? ProtoFields(plaintext).message(4) {
            for entry in closure.entries {
                if let field = VCSEC.ClosureField(rawValue: entry.field), entry.value == .varint(3) {
                    receivedClosureFields.append(field)
                    closures[field] = .open
                }
            }
        }
        return Data()   // empty FromVCSECMessage = success
    }

    private func executeCarServer() -> Data {
        var s = ProtoWriter(); s.message(shift.rawValue, Data())
        var drive = ProtoWriter(); drive.message(1, s.data)
        var vehicleData = ProtoWriter(); vehicleData.message(5, drive.data)
        var response = ProtoWriter(); response.message(2, vehicleData.data)
        return response.data
    }

    private func statusMessage() -> Data {
        var c = ProtoWriter()
        for (field, state) in closures { c.enumValue(field.rawValue, Int32(state.rawValue)) }
        var status = ProtoWriter()
        status.message(1, c.data)
        status.enumValue(3, Int32(VCSEC.SleepStatus.awake.rawValue))
        var from = ProtoWriter()
        from.message(1, status.data)
        return from.data
    }
}

/// Transport that hands every outgoing message to the simulated vehicle and delivers its replies
/// asynchronously, like the BLE indication callback would.
final class SimulatedTransport: VehicleTransport, @unchecked Sendable {
    let vehicle: SimulatedVehicle
    private var handler: (@Sendable (Data) -> Void)?
    private(set) var isConnected = false

    init(vehicle: SimulatedVehicle) { self.vehicle = vehicle }

    func connect(localName: String, knownPeripheral: UUID?, timeout: TimeInterval) async throws -> UUID {
        guard localName == VIN.bleLocalName(vehicle.vin) else { throw TransportError.vehicleNotFound }
        isConnected = true
        return UUID()
    }

    func send(_ message: Data) async throws {
        guard isConnected else { throw TransportError.notConnected }
        let replies = vehicle.handle(message)
        let handler = self.handler
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.01) {
            for reply in replies { handler?(reply) }
        }
    }

    func disconnect() async { isConnected = false }
    func setReceiveHandler(_ handler: @escaping @Sendable (Data) -> Void) { self.handler = handler }
    func setDisconnectHandler(_ handler: @escaping @Sendable () -> Void) {}
}

final class SimulatedVehicleTests: XCTestCase {
    let vin = "5YJYGDEE0NF000001"

    func makeLink(whitelisted: Bool = true) -> (VehicleLink, SimulatedVehicle) {
        let vehicle = SimulatedVehicle(vin: vin)
        let key = SoftwareVehicleKey()
        if whitelisted { vehicle.whitelisted.insert(key.publicKeyX963) }
        return (VehicleLink(transport: SimulatedTransport(vehicle: vehicle), key: key, vin: vin), vehicle)
    }

    func testHandshakeStatusAndDoorCommandEndToEnd() async throws {
        let (link, vehicle) = makeLink()
        _ = try await link.connect(knownPeripheral: nil, timeout: 2)
        try await link.startSession(.vehicleSecurity)
        let status = try await link.vcsecStatus(timeout: 2)
        XCTAssertEqual(status.closures.state(of: .frontPassengerDoor), .closed)

        let profile = VehicleProfile(vin: vin, steeringSide: .left, nickname: "Y", pairedAt: Date(),
                                     keyStorage: .software, peripheralID: nil)
        let service = DoorCommandService(channel: { link }, profile: { profile }, acceptInactiveGear: { false },
                                         log: DiagnosticsLog(), sleep: { _ in try? await Task.sleep(nanoseconds: 50_000_000) })
        let outcome = await service.open(.frontRight, deadline: Date().addingTimeInterval(20))
        XCTAssertEqual(outcome, .confirmedOpen(.frontRight))
        XCTAssertEqual(vehicle.receivedClosureFields, [.frontPassengerDoor])
    }

    func testUnpairedKeyIsRejectedAtHandshake() async throws {
        let (link, _) = makeLink(whitelisted: false)
        _ = try await link.connect(knownPeripheral: nil, timeout: 2)
        do {
            try await link.startSession(.vehicleSecurity)
            XCTFail("handshake should fail for an unknown key")
        } catch {
            XCTAssertEqual(error as? LinkError, .keyNotPaired)
        }
    }

    func testAuthenticatedReplyIsMarkedAuthenticated() async throws {
        let (link, _) = makeLink()
        _ = try await link.connect(knownPeripheral: nil, timeout: 2)
        try await link.startSession(.vehicleSecurity)
        let reply = try await link.sendVCSECCommand(VCSEC.openDoorRequest(.rearDriverDoor), timeout: 2)
        XCTAssertTrue(reply.authenticated)
        XCTAssertEqual(reply.message, .empty)
    }

    func testForgedReplyIsDroppedAndTimesOut() async throws {
        let (link, vehicle) = makeLink()
        _ = try await link.connect(knownPeripheral: nil, timeout: 2)
        try await link.startSession(.vehicleSecurity)
        vehicle.tamperResponses = true
        do {
            _ = try await link.sendVCSECCommand(VCSEC.openDoorRequest(.rearDriverDoor), timeout: 1)
            XCTFail("a reply with a bad tag must never be accepted")
        } catch {
            XCTAssertEqual(error as? LinkError, .timedOut)
        }
    }

    func testInfotainmentGearRead() async throws {
        let (link, vehicle) = makeLink()
        vehicle.shift = .drive
        _ = try await link.connect(knownPeripheral: nil, timeout: 2)
        try await link.startSession(.infotainment)
        let payload = try await link.sendInfotainmentAction(CarServer.getDriveStateRequest(), timeout: 2)
        XCTAssertEqual(try CarServer.parseDriveState(payload).shiftState, .drive)
    }

    func testCountersIncreaseAcrossCommands() async throws {
        let (link, vehicle) = makeLink()
        _ = try await link.connect(knownPeripheral: nil, timeout: 2)
        try await link.startSession(.vehicleSecurity)
        for _ in 0..<3 {
            _ = try await link.sendVCSECCommand(VCSEC.openDoorRequest(.frontDriverDoor), timeout: 2)
        }
        XCTAssertEqual(vehicle.receivedClosureFields.count, 3)   // the vehicle accepted all three counters
    }
}
