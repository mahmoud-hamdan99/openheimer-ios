import Foundation

// Field numbers: teslamotors/vehicle-command pkg/protocol/protobuf/vcsec.proto, keys.proto,
// errors.proto (Apache-2.0).

enum VCSEC {
    /// VCSEC.ClosureMoveRequest field numbers. The proto names them by *driver/passenger*, not by
    /// left/right — see `Door.closureField(for:)` for the steering-side mapping.
    enum ClosureField: Int, CaseIterable, Sendable {
        case frontDriverDoor = 1
        case frontPassengerDoor = 2
        case rearDriverDoor = 3
        case rearPassengerDoor = 4
        // 5 rearTrunk, 6 frontTrunk, 7 chargePort, 8 tonneau — deliberately not modelled:
        // Openheimer must never be able to address anything other than a door.
    }

    enum ClosureMoveType: Int32 {
        case none = 0, move = 1, stop = 2, open = 3, close = 4
    }

    enum ClosureState: UInt32, Sendable, CustomStringConvertible {
        case closed = 0, open = 1, ajar = 2, unknown = 3, failedUnlatch = 4, opening = 5, closing = 6

        var isOpen: Bool { self == .open || self == .ajar || self == .opening }

        var description: String {
            switch self {
            case .closed: return "closed"
            case .open: return "open"
            case .ajar: return "ajar"
            case .unknown: return "unknown"
            case .failedUnlatch: return "failed to unlatch"
            case .opening: return "opening"
            case .closing: return "closing"
            }
        }
    }

    enum LockState: UInt32, Sendable {
        case unlocked = 0, locked = 1, internalLocked = 2, selectiveUnlocked = 3
    }

    enum SleepStatus: UInt32, Sendable {
        case unknown = 0, awake = 1, asleep = 2
    }

    enum RKEAction: Int32 {
        case unlock = 0, lock = 1, wakeVehicle = 30
    }

    enum KeyRole: Int32 {
        case owner = 2, driver = 3
    }

    enum KeyFormFactor: Int32 {
        case iosDevice = 6
    }

    enum GenericError: UInt32, Sendable {
        case none = 0, unknown = 1, closuresOpen = 2, alreadyOn = 3, disabledForUserCommand = 4
        case vehicleNotInPark = 5, unauthorized = 6, notAllowedOverTransport = 7

        var userMessage: String {
            switch self {
            case .vehicleNotInPark: return "The car says it is not in Park."
            case .unauthorized: return "The car refused: not authorized."
            case .notAllowedOverTransport: return "The car does not allow this command over Bluetooth."
            case .disabledForUserCommand: return "This command is disabled on the car."
            case .closuresOpen: return "The car refused because a closure is open."
            case .alreadyOn: return "Already in that state."
            case .none, .unknown: return "The car rejected the command."
            }
        }
    }

    // MARK: Outgoing (UnsignedMessage)

    /// UnsignedMessage { InformationRequest InformationRequest = 1 { type = GET_STATUS (0) } }
    static func getStatusRequest() -> Data {
        var info = ProtoWriter()
        info.enumValue(1, 0)                 // INFORMATION_REQUEST_TYPE_GET_STATUS (default; omitted)
        var w = ProtoWriter()
        w.message(1, info.data)
        return w.data
    }

    /// UnsignedMessage { RKEAction_E RKEAction = 2 } (oneof member: always written)
    static func rkeAction(_ action: RKEAction) -> Data {
        var w = ProtoWriter()
        w.enumValue(2, action.rawValue, force: true)
        return w.data
    }

    /// UnsignedMessage { ClosureMoveRequest closureMoveRequest = 4 { <exactly one door> = OPEN } }
    static func openDoorRequest(_ field: ClosureField) -> Data {
        var closure = ProtoWriter()
        closure.enumValue(field.rawValue, ClosureMoveType.open.rawValue)
        var w = ProtoWriter()
        w.message(4, closure.data)
        return w.data
    }

    /// The add-key request, sent raw (not inside a RoutableMessage) exactly like
    /// vehicle-command `SendAddKeyRequestWithRole`:
    /// ToVCSECMessage { SignedMessage signedMessage = 1 {
    ///     bytes protobufMessageAsBytes = 2  -> UnsignedMessage { WhitelistOperation = 16 {
    ///         addKeyToWhitelistAndAddPermissions = 5 { key = 1 { PublicKeyRaw = 1 }, keyRole = 4 },
    ///         metadataForKey = 6 { keyFormFactor = 1 } } }
    ///     SignatureType signatureType = 3 -> SIGNATURE_TYPE_PRESENT_KEY (2) } }
    static func addKeyRequest(publicKey: Data, role: KeyRole, formFactor: KeyFormFactor) -> Data {
        var pk = ProtoWriter()
        pk.bytes(1, publicKey)

        var permission = ProtoWriter()
        permission.message(1, pk.data)
        permission.enumValue(4, role.rawValue)

        var metadata = ProtoWriter()
        metadata.enumValue(1, formFactor.rawValue)

        var whitelistOp = ProtoWriter()
        whitelistOp.message(5, permission.data)
        whitelistOp.message(6, metadata.data)

        var unsigned = ProtoWriter()
        unsigned.message(16, whitelistOp.data)

        var signed = ProtoWriter()
        signed.bytes(2, unsigned.data)
        signed.enumValue(3, 2)          // SIGNATURE_TYPE_PRESENT_KEY

        var envelope = ProtoWriter()
        envelope.message(1, signed.data)
        return envelope.data
    }

    // MARK: Incoming (FromVCSECMessage)

    struct ClosureStatuses: Equatable, Sendable {
        var states: [ClosureField: ClosureState]

        func state(of field: ClosureField) -> ClosureState { states[field] ?? .closed }
    }

    struct VehicleStatus: Equatable, Sendable {
        var closures: ClosureStatuses
        var lockState: LockState?
        var sleepStatus: SleepStatus?
    }

    struct CommandStatus: Equatable, Sendable {
        var operationStatus: UInt32           // 0 OK, 1 WAIT, 2 ERROR
        var signedMessageInformation: UInt32?
        var whitelistOperationInformation: UInt32?
    }

    enum FromVCSEC: Equatable, Sendable {
        case empty                              // no sub-message: success for non-whitelist ops
        case vehicleStatus(VehicleStatus)
        case commandStatus(CommandStatus)
        case nominalError(GenericError?, raw: UInt32)
        case other(Int)

        init(decoding raw: Data) throws {
            let f = try ProtoFields(raw)
            switch f.oneofCase([1, 4, 16, 17, 46]) {
            case nil:
                self = .empty
            case 1:
                let s = try f.message(1)!
                var states: [ClosureField: ClosureState] = [:]
                if let c = try s.message(1) {
                    for field in ClosureField.allCases {
                        states[field] = ClosureState(rawValue: c.uint32(field.rawValue)) ?? .unknown
                    }
                }
                self = .vehicleStatus(VehicleStatus(
                    closures: ClosureStatuses(states: states),
                    lockState: s.has(2) ? LockState(rawValue: s.uint32(2)) : .unlocked,
                    sleepStatus: SleepStatus(rawValue: s.uint32(3))))
            case 4:
                let c = try f.message(4)!
                var status = CommandStatus(operationStatus: c.uint32(1))
                if let sm = try c.message(2) { status.signedMessageInformation = sm.uint32(2) }
                if let wl = try c.message(3) { status.whitelistOperationInformation = wl.uint32(1) }
                self = .commandStatus(status)
            case 46:
                let e = try f.message(46)!
                let raw = e.uint32(1)
                self = .nominalError(GenericError(rawValue: raw), raw: raw)
            case let other?:
                self = .other(other)
            }
        }
    }
}
