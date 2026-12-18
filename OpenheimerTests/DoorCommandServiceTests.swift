import XCTest
@testable import Openheimer

/// Scripted stand-in for the vehicle link. Records every door command it is asked to transmit.
final class FakeChannel: VehicleChannel, @unchecked Sendable {
    private let lock = NSLock()
    private func locked<T>(_ body: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try body() }

    var connected = false
    var connectError: Error?
    var sessions: Set<Domain> = []
    var shift: CarServer.ShiftState? = .park
    var speed: UInt32? = 0
    var sleepStatus: VCSEC.SleepStatus = .awake
    var doorStates: [VCSEC.ClosureField: VCSEC.ClosureState] = [:]
    var stateAfterCommand: VCSEC.ClosureState? = .open
    var commandScript: [Result<VCSECReply, LinkError>] = []
    var commandDelayNanos: UInt64 = 0
    var infotainmentNeedsWake = false

    private(set) var sentDoorCommands: [Data] = []
    private(set) var wakeCount = 0
    private(set) var handshakes: [Domain] = []

    var isConnected: Bool { get async { locked { connected } } }

    func connect(knownPeripheral: UUID?, timeout: TimeInterval) async throws -> UUID {
        try locked {
            if let connectError { throw connectError }
            connected = true
            return UUID()
        }
    }

    func hasSession(_ domain: Domain) async -> Bool { locked { sessions.contains(domain) } }

    func startSession(_ domain: Domain) async throws {
        try locked {
            handshakes.append(domain)
            if domain == .infotainment, infotainmentNeedsWake, wakeCount == 0 { throw LinkError.timedOut }
            sessions.insert(domain)
        }
    }

    func vcsecStatus(timeout: TimeInterval) async throws -> VCSEC.VehicleStatus {
        locked {
            VCSEC.VehicleStatus(closures: .init(states: doorStates), lockState: .unlocked, sleepStatus: sleepStatus)
        }
    }

    func sendVCSECCommand(_ unsignedMessage: Data, timeout: TimeInterval) async throws -> VCSECReply {
        if unsignedMessage == VCSEC.rkeAction(.wakeVehicle) {
            locked { wakeCount += 1 }
            return VCSECReply(message: .empty, authenticated: true)
        }
        let delay = locked { () -> UInt64 in
            sentDoorCommands.append(unsignedMessage)
            return commandDelayNanos
        }
        if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
        let scripted: Result<VCSECReply, LinkError>? = locked { commandScript.isEmpty ? nil : commandScript.removeFirst() }
        if case .failure(let error)? = scripted { throw error }
        locked {
            if let state = stateAfterCommand, let field = Self.doorField(in: unsignedMessage) { doorStates[field] = state }
        }
        return (try? scripted?.get()) ?? VCSECReply(message: .empty, authenticated: true)
    }

    func sendInfotainmentAction(_ action: Data, timeout: TimeInterval) async throws -> Data {
        locked {
            var drive = ProtoWriter()
            if let shift { var s = ProtoWriter(); s.message(shift.rawValue, Data()); drive.message(1, s.data) }
            if let speed { drive.uint32(102, speed, force: true) }
            var vehicleData = ProtoWriter(); vehicleData.message(5, drive.data)
            var response = ProtoWriter(); response.message(2, vehicleData.data)
            return response.data
        }
    }

    static func doorField(in unsignedMessage: Data) -> VCSEC.ClosureField? {
        guard let closure = try? ProtoFields(unsignedMessage).message(4),
              let first = closure.entries.first else { return nil }
        return VCSEC.ClosureField(rawValue: first.field)
    }
}

final class TestClock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 2_000_000_000)
}

final class DoorCommandServiceTests: XCTestCase {
    var channel: FakeChannel!
    var clock: TestClock!
    var acceptInactive = false
    var steering: SteeringSide = .left
    var paired = true
    var channelRequested = false

    override func setUp() {
        super.setUp()
        resetState()
    }

    func resetState() {
        channel = FakeChannel()
        clock = TestClock()
        acceptInactive = false
        steering = .left
        paired = true
        channelRequested = false
    }

    func makeService() -> DoorCommandService {
        let channel = self.channel!
        let clock = self.clock!
        return DoorCommandService(
            channel: { [unowned self] in self.channelRequested = true; return channel },
            profile: { [unowned self] in
                self.paired ? VehicleProfile(vin: "5YJYGDEE0NF000000", steeringSide: self.steering, nickname: "Y",
                                             pairedAt: Date(), keyStorage: .software, peripheralID: nil) : nil
            },
            acceptInactiveGear: { [unowned self] in self.acceptInactive },
            log: DiagnosticsLog(),
            now: { clock.now },
            sleep: { _ in })
    }

    var deadline: Date { clock.now.addingTimeInterval(28) }

    // MARK: Happy path & routing

    func testOpensOnlyTheSelectedDoorAndConfirms() async {
        let outcome = await makeService().open(.frontLeft, deadline: deadline)
        XCTAssertEqual(outcome, .confirmedOpen(.frontLeft))
        XCTAssertEqual(channel.sentDoorCommands, [VCSEC.openDoorRequest(.frontDriverDoor)])
    }

    func testEveryDoorRoutesToItsOwnFieldInBothSteeringConfigurations() async {
        for side in SteeringSide.allCases {
            for door in Door.allCases {
                resetState()
                steering = side
                let outcome = await makeService().open(door, deadline: deadline)
                XCTAssertEqual(outcome, .confirmedOpen(door))
                XCTAssertEqual(channel.sentDoorCommands, [VCSEC.openDoorRequest(door.closureField(for: side))],
                               "\(door) / \(side)")
            }
        }
    }

    func testAcceptedButUnconfirmedIsReportedHonestly() async {
        channel.stateAfterCommand = nil   // car accepts, but status never shows the door open
        let outcome = await makeService().open(.rearRight, deadline: deadline)
        XCTAssertEqual(outcome, .acceptedUnconfirmed(.rearRight))
        XCTAssertEqual(outcome.tone, .caution)
    }

    func testFailedUnlatchIsARejection() async {
        channel.stateAfterCommand = .failedUnlatch
        guard case .rejected(.rearLeft, _) = await makeService().open(.rearLeft, deadline: deadline) else {
            return XCTFail()
        }
    }

    // MARK: Park safety

    func testRefusesWhenNotInPark() async {
        channel.shift = .drive
        let outcome = await makeService().open(.frontLeft, deadline: deadline)
        XCTAssertEqual(outcome, .notSent(.frontLeft, .notParked("D")))
        XCTAssertTrue(channel.sentDoorCommands.isEmpty)
    }

    func testRefusesWhenGearUnknownByDefault() async {
        channel.shift = .invalid
        guard case .notSent(_, .parkUnverified) = await makeService().open(.frontLeft, deadline: deadline) else {
            return XCTFail()
        }
        XCTAssertTrue(channel.sentDoorCommands.isEmpty)
    }

    func testInactiveGearAcceptedOnlyWhenOptedInAndStationary() async {
        channel.shift = .invalid
        channel.speed = 0
        acceptInactive = true
        let outcome1 = await makeService().open(.frontLeft, deadline: deadline)
        XCTAssertEqual(outcome1, .confirmedOpen(.frontLeft))

        resetState()
        channel.shift = .invalid
        channel.speed = 8
        acceptInactive = true
        guard case .notSent(_, .parkUnverified) = await makeService().open(.frontLeft, deadline: deadline) else {
            return XCTFail()
        }
    }

    func testWakesSleepingCarBeforeCheckingPark() async {
        channel.sleepStatus = .asleep
        channel.infotainmentNeedsWake = true
        let outcome2 = await makeService().open(.frontRight, deadline: deadline)
        XCTAssertEqual(outcome2, .confirmedOpen(.frontRight))
        XCTAssertEqual(channel.wakeCount, 1)
    }

    // MARK: Never send when unnecessary or impossible

    func testAlreadyOpenDoorIsNotSentAgain() async {
        channel.doorStates[.frontDriverDoor] = .open
        let outcome3 = await makeService().open(.frontLeft, deadline: deadline)
        XCTAssertEqual(outcome3, .alreadyOpen(.frontLeft))
        XCTAssertTrue(channel.sentDoorCommands.isEmpty)
    }

    func testNotPairedNeverTouchesTheRadio() async {
        paired = false
        let outcome4 = await makeService().open(.frontLeft, deadline: deadline)
        XCTAssertEqual(outcome4, .notSent(.frontLeft, .notPaired))
        XCTAssertFalse(channelRequested)
    }

    func testBluetoothOffIsReported() async {
        channel.connectError = TransportError.bluetoothUnavailable(.poweredOff)
        let outcome5 = await makeService().open(.frontLeft, deadline: deadline)
        XCTAssertEqual(outcome5, .notSent(.frontLeft, .bluetooth(.poweredOff)))
    }

    func testUnreachableVehicleIsReported() async {
        channel.connectError = TransportError.vehicleNotFound
        let outcome6 = await makeService().open(.frontLeft, deadline: deadline)
        XCTAssertEqual(outcome6, .notSent(.frontLeft, .vehicleUnreachable))
    }

    // MARK: No automatic retries of uncertain outcomes

    func testTimeoutIsUncertainAndNeverRetried() async {
        channel.commandScript = [.failure(.timedOut), .success(VCSECReply(message: .empty, authenticated: true))]
        guard case .uncertain(.frontLeft, _) = await makeService().open(.frontLeft, deadline: deadline) else {
            return XCTFail()
        }
        XCTAssertEqual(channel.sentDoorCommands.count, 1)
    }

    func testDisconnectDuringSendIsUncertain() async {
        channel.commandScript = [.failure(.disconnected)]
        guard case .uncertain = await makeService().open(.frontLeft, deadline: deadline) else { return XCTFail() }
        XCTAssertEqual(channel.sentDoorCommands.count, 1)
    }

    func testBusyIsRejectedNotRetried() async {
        channel.commandScript = [.failure(.busy)]
        guard case .rejected = await makeService().open(.frontLeft, deadline: deadline) else { return XCTFail() }
        XCTAssertEqual(channel.sentDoorCommands.count, 1)
    }

    func testVehicleNotInParkErrorIsRejection() async {
        channel.commandScript = [.failure(.vehicleError(.vehicleNotInPark, raw: 5))]
        let outcome = await makeService().open(.frontLeft, deadline: deadline)
        XCTAssertEqual(outcome, .rejected(.frontLeft, VCSEC.GenericError.vehicleNotInPark.userMessage))
    }

    func testSessionDesyncIsResentExactlyOnce() async {
        channel.commandScript = [.failure(.protocolFault(.invalidTokenOrCounter, raw: 6))]
        let outcome7 = await makeService().open(.frontLeft, deadline: deadline)
        XCTAssertEqual(outcome7, .confirmedOpen(.frontLeft))
        XCTAssertEqual(channel.sentDoorCommands.count, 2)
        XCTAssertEqual(channel.handshakes.filter { $0 == .vehicleSecurity }.count, 2)

        resetState()
        channel.commandScript = [.failure(.protocolFault(.timeExpired, raw: 17)),
                                 .failure(.protocolFault(.timeExpired, raw: 17))]
        guard case .rejected = await makeService().open(.frontLeft, deadline: deadline) else { return XCTFail() }
        XCTAssertEqual(channel.sentDoorCommands.count, 2)
    }

    func testNonSyncFaultIsNotResent() async {
        channel.commandScript = [.failure(.protocolFault(.insufficientPrivileges, raw: 7))]
        guard case .rejected = await makeService().open(.frontLeft, deadline: deadline) else { return XCTFail() }
        XCTAssertEqual(channel.sentDoorCommands.count, 1)
    }

    // MARK: Duplicate-command prevention

    func testConcurrentCommandsAreRejected() async {
        channel.commandDelayNanos = 300_000_000
        let service = makeService()
        async let a = service.open(.frontLeft, deadline: deadline)
        async let b = service.open(.rearRight, deadline: deadline)
        let outcomes = await [a, b]
        XCTAssertEqual(outcomes.filter { if case .notSent(_, .anotherCommandInProgress) = $0 { return true }; return false }.count, 1)
        XCTAssertEqual(channel.sentDoorCommands.count, 1)
    }

    func testPerDoorCooldown() async {
        channel.stateAfterCommand = nil
        let service = makeService()
        _ = await service.open(.frontLeft, deadline: deadline)
        guard case .notSent(_, .coolingDown) = await service.open(.frontLeft, deadline: deadline) else { return XCTFail() }
        XCTAssertEqual(channel.sentDoorCommands.count, 1)

        clock.now = clock.now.addingTimeInterval(DoorCommandService.perDoorCooldown + 0.1)
        _ = await service.open(.frontLeft, deadline: deadline)
        XCTAssertEqual(channel.sentDoorCommands.count, 2)
    }
}
