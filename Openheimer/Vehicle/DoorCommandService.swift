import Foundation

/// What the Park check concluded.
enum ParkVerdict: Equatable, Sendable {
    case parked(inferred: Bool)
    case notParked(String)
    case unverified(String)
}

/// The operations `DoorCommandService` needs from the protocol layer (VehicleLink in production,
/// a scripted fake in tests).
protocol VehicleChannel: Sendable {
    var isConnected: Bool { get async }
    func connect(knownPeripheral: UUID?, timeout: TimeInterval) async throws -> UUID
    func hasSession(_ domain: Domain) async -> Bool
    func startSession(_ domain: Domain) async throws
    func vcsecStatus(timeout: TimeInterval) async throws -> VCSEC.VehicleStatus
    func sendVCSECCommand(_ unsignedMessage: Data, timeout: TimeInterval) async throws -> VCSECReply
    func sendInfotainmentAction(_ action: Data, timeout: TimeInterval) async throws -> Data
}

extension VehicleLink: VehicleChannel {}

/// Orchestrates one deliberate door-unlatch, enforcing every safety rule in one place:
///
/// * One command at a time; per-door and global cooldowns against double taps.
/// * Only the single ClosureMoveRequest field mapped from the selected door is ever sent.
/// * Park must be verified (authenticated CarServer drive state) before anything is sent.
/// * Nothing is ever sent automatically: this runs only from an explicit user action.
/// * An uncertain outcome is reported, never retried. The single resend allowed is after a
///   protocol-level *rejection* caused by session desync, which the car guarantees was not executed.
actor DoorCommandService {
    static let perDoorCooldown: TimeInterval = 5
    static let globalCooldown: TimeInterval = 1.5
    /// Time kept in reserve for sending + confirming once Park is verified.
    static let commandReserve: TimeInterval = 7

    private let channel: () async throws -> VehicleChannel
    private let profile: () async -> VehicleProfile?
    private let acceptInactiveGear: () -> Bool
    private let log: DiagnosticsLog
    private let now: () -> Date
    private let sleep: (TimeInterval) async -> Void

    private var inFlight = false
    private var lastTransmission: [Door: Date] = [:]
    private var lastAnyTransmission: Date = .distantPast

    init(channel: @escaping () async throws -> VehicleChannel,
         profile: @escaping () async -> VehicleProfile?,
         acceptInactiveGear: @escaping () -> Bool = { Preferences.acceptInactiveGearWhenStationary },
         log: DiagnosticsLog = .shared,
         now: @escaping () -> Date = { Date() },
         sleep: @escaping (TimeInterval) async -> Void = { seconds in
             try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
         }) {
        self.channel = channel
        self.profile = profile
        self.acceptInactiveGear = acceptInactiveGear
        self.log = log
        self.now = now
        self.sleep = sleep
    }

    var isBusy: Bool { inFlight }

    /// Unlatches `door`. `deadline` bounds the whole operation (Siri gives intents ~30 s).
    func open(_ door: Door, deadline: Date,
              progress: @escaping @Sendable (DoorCommandStage) -> Void = { _ in }) async -> DoorOutcome {
        // Single-flight check and set happen before any suspension point.
        guard !inFlight else { return .notSent(door, .anotherCommandInProgress) }
        let start = now()
        if let last = lastTransmission[door], start.timeIntervalSince(last) < Self.perDoorCooldown {
            return .notSent(door, .coolingDown(seconds: Int((Self.perDoorCooldown - start.timeIntervalSince(last)).rounded(.up))))
        }
        if start.timeIntervalSince(lastAnyTransmission) < Self.globalCooldown {
            return .notSent(door, .coolingDown(seconds: 2))
        }
        inFlight = true
        defer { inFlight = false }

        let outcome = await run(door, deadline: deadline, progress: progress)
        log.record(outcome.tone == .failure ? .warning : .info, "\(door.title): \(outcome.title) — \(outcome.detail)")
        return outcome
    }

    private func remaining(_ deadline: Date) -> TimeInterval { deadline.timeIntervalSince(now()) }

    private func run(_ door: Door, deadline: Date,
                     progress: @escaping @Sendable (DoorCommandStage) -> Void) async -> DoorOutcome {
        guard let profile = await profile() else { return .notSent(door, .notPaired) }
        let field = door.closureField(for: profile.steeringSide)

        let link: VehicleChannel
        do { link = try await channel() } catch { return .notSent(door, .keyUnavailable) }

        // 1. Connect.
        progress(.connecting)
        if await !link.isConnected {
            do {
                _ = try await link.connect(knownPeripheral: profile.peripheralID,
                                           timeout: min(10, max(1, remaining(deadline) - Self.commandReserve)))
            } catch TransportError.bluetoothUnavailable(let state) {
                return .notSent(door, .bluetooth(state))
            } catch {
                return .notSent(door, .vehicleUnreachable)
            }
        }

        // 2. Authenticated VCSEC session (fresh handshake each time a link is established).
        progress(.securing)
        if await !link.hasSession(.vehicleSecurity) {
            if let blocked = await establish(.vehicleSecurity, on: link, door: door, deadline: deadline) {
                return blocked
            }
        }

        // 3. Current door state (read-only). Don't send if the door is already open.
        let status = try? await link.vcsecStatus(timeout: 3)
        if let status, status.closures.state(of: field).isOpen { return .alreadyOpen(door) }

        // 4. Park verification.
        progress(.checkingPark)
        switch await verifyPark(link: link, asleep: status?.sleepStatus == .asleep, deadline: deadline, progress: progress) {
        case .parked(let inferred):
            if inferred { log.record(.info, "Park inferred from inactive gear and zero speed (setting enabled).") }
        case .notParked(let gear):
            return .notSent(door, .notParked(gear))
        case .unverified(let why):
            return .notSent(door, .parkUnverified(why))
        }

        // 5. Transmit exactly one door field. From here on, the outcome may be uncertain.
        guard await link.isConnected else { return .notSent(door, .connectionLost) }
        progress(.sending)
        let command = VCSEC.openDoorRequest(field)
        var resentAfterSync = false
        while true {
            lastTransmission[door] = now()
            lastAnyTransmission = now()
            do {
                _ = try await link.sendVCSECCommand(command, timeout: max(2, min(6, remaining(deadline) - 1)))
                break
            } catch LinkError.protocolFault(let fault, let raw) {
                if fault?.isSessionSyncFault == true, !resentAfterSync, remaining(deadline) > 5 {
                    // The car rejected the message before executing it; refresh and resend once.
                    resentAfterSync = true
                    log.record(.warning, "Session desync (fault \(raw)); re-handshaking and resending once.")
                    if let blocked = await establish(.vehicleSecurity, on: link, door: door, deadline: deadline) {
                        return blocked
                    }
                    continue
                }
                return .rejected(door, fault?.userMessage ?? "Protocol fault \(raw).")
            } catch LinkError.vehicleError(let error, let raw) {
                return .rejected(door, error?.userMessage ?? "Vehicle error \(raw).")
            } catch LinkError.busy {
                return .rejected(door, "The car is busy and did not act on the command. Try again.")
            } catch LinkError.notConnected {
                return .notSent(door, .connectionLost)
            } catch LinkError.malformedResponse {
                return .uncertain(door, "The car's reply could not be read.")
            } catch {
                return .uncertain(door, "No reply from the car.")
            }
        }

        // 6. Confirm from the car's own closure status.
        progress(.confirming)
        for _ in 0..<4 {
            await sleep(0.6)
            guard remaining(deadline) > 0.5 else { break }
            guard let s = try? await link.vcsecStatus(timeout: min(2, remaining(deadline))) else { continue }
            let state = s.closures.state(of: field)
            if state.isOpen { return .confirmedOpen(door) }
            if state == .failedUnlatch { return .rejected(door, "The car reports the door failed to unlatch.") }
        }
        return .acceptedUnconfirmed(door)
    }

    /// Runs a handshake with retries until the deadline (minus the command reserve).
    private func establish(_ domain: Domain, on link: VehicleChannel, door: Door, deadline: Date) async -> DoorOutcome? {
        var lastError = "timed out"
        while remaining(deadline) > Self.commandReserve - 2 {
            do {
                try await link.startSession(domain)
                return nil
            } catch LinkError.keyNotPaired {
                return .notSent(door, .keyNotRecognized)
            } catch LinkError.disconnected, LinkError.notConnected {
                return .notSent(door, .connectionLost)
            } catch {
                lastError = String(describing: error)
                await sleep(0.4)
            }
        }
        return .notSent(door, .sessionFailed(lastError))
    }

    /// Reads the gear over an authenticated Infotainment session, waking the car if needed.
    func verifyPark(link: VehicleChannel, asleep: Bool, deadline: Date,
                    progress: @escaping @Sendable (DoorCommandStage) -> Void) async -> ParkVerdict {
        if await !link.hasSession(.infotainment) {
            var woke = false
            if asleep {
                progress(.wakingCar)
                woke = await wake(link, deadline: deadline)
            }
            var established = false
            while remaining(deadline) > Self.commandReserve {
                do {
                    try await link.startSession(.infotainment)
                    established = true
                    break
                } catch LinkError.keyNotPaired {
                    return .unverified("this key is not yet enabled for the car's computer")
                } catch LinkError.disconnected, LinkError.notConnected {
                    return .unverified("connection lost")
                } catch {
                    // Infotainment is asleep or still booting (it can take 4–16 s after a wake).
                    if !woke {
                        progress(.wakingCar)
                        woke = await wake(link, deadline: deadline)
                    }
                    await sleep(0.8)
                }
            }
            guard established else { return .unverified("the car's computer did not wake in time") }
            progress(.checkingPark)
        }

        let drive: CarServer.DriveState
        do {
            let payload = try await link.sendInfotainmentAction(CarServer.getDriveStateRequest(),
                                                                timeout: max(2, min(4, remaining(deadline) - 5)))
            drive = try CarServer.parseDriveState(payload)
        } catch LinkError.unauthenticatedResponse {
            return .unverified("the gear reading was not authenticated")
        } catch {
            return .unverified("the car did not report its gear")
        }
        return Self.judge(drive, acceptInactiveGear: acceptInactiveGear())
    }

    /// Pure Park decision, unit-tested exhaustively.
    static func judge(_ drive: CarServer.DriveState, acceptInactiveGear: Bool) -> ParkVerdict {
        switch drive.shiftState {
        case .park?:
            return .parked(inferred: false)
        case .reverse?, .neutral?, .drive?:
            return .notParked(drive.shiftState!.description)
        case .invalid?, .sna?, nil:
            let stationary = (drive.speed ?? 0) == 0
            if acceptInactiveGear && stationary { return .parked(inferred: true) }
            return .unverified(drive.shiftState == nil ? "no gear reported" : "gear reported as \(drive.shiftState!.description)")
        }
    }

    private func wake(_ link: VehicleChannel, deadline: Date) async -> Bool {
        do {
            _ = try await link.sendVCSECCommand(VCSEC.rkeAction(.wakeVehicle),
                                                timeout: max(2, min(4, remaining(deadline) - Self.commandReserve)))
            log.record(.info, "Wake request sent to the car.")
            return true
        } catch {
            log.record(.warning, "Wake request failed: \(error)")
            return false
        }
    }
}
