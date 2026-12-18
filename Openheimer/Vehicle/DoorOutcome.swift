import Foundation

/// Why a command was *not transmitted*. Nothing was sent to the car in any of these cases.
enum BlockedReason: Equatable, Sendable {
    case anotherCommandInProgress
    case coolingDown(seconds: Int)
    case notPaired
    case keyNotRecognized
    case bluetooth(BluetoothAvailability)
    case vehicleUnreachable
    case connectionLost
    case notParked(String)
    case parkUnverified(String)
    case sessionFailed(String)
    case keyUnavailable

    var message: String {
        switch self {
        case .anotherCommandInProgress: return "Another door command is already in progress."
        case .coolingDown(let s): return "Please wait \(s) second\(s == 1 ? "" : "s") before sending another command to this door."
        case .notPaired: return "Openheimer is not paired with a car yet."
        case .keyNotRecognized: return "The car does not recognise this iPhone's key. Pair again from Settings."
        case .bluetooth(let state):
            switch state {
            case .poweredOff: return "Bluetooth is turned off."
            case .unauthorized: return "Openheimer is not allowed to use Bluetooth. Enable it in Settings › Privacy › Bluetooth."
            case .unsupported: return "This device does not support Bluetooth LE."
            default: return "Bluetooth is not ready."
            }
        case .vehicleUnreachable: return "Couldn't reach your Tesla. Make sure you're close to the car."
        case .connectionLost: return "The Bluetooth connection dropped before anything was sent."
        case .notParked(let gear): return "The car is in \(gear), not Park. Doors are only unlatched in Park."
        case .parkUnverified(let why): return "Couldn't confirm the car is in Park (\(why)). Nothing was sent."
        case .sessionFailed(let why): return "Secure session with the car failed (\(why)). Nothing was sent."
        case .keyUnavailable: return "The vehicle key is unavailable. Unlock your iPhone and try again."
        }
    }
}

/// The result of a deliberate door command. Transmission and physical state are kept distinct.
enum DoorOutcome: Equatable, Sendable {
    /// The car reported the door open/ajar after the command.
    case confirmedOpen(Door)
    /// The door was already open; nothing was sent.
    case alreadyOpen(Door)
    /// The car accepted the command but did not report the door as open afterwards.
    case acceptedUnconfirmed(Door)
    /// The car explicitly refused (nothing happened).
    case rejected(Door, String)
    /// The command was transmitted but its outcome is unknown. Never retried automatically.
    case uncertain(Door, String)
    /// Blocked before transmission.
    case notSent(Door, BlockedReason)

    var door: Door {
        switch self {
        case .confirmedOpen(let d), .alreadyOpen(let d), .acceptedUnconfirmed(let d),
             .rejected(let d, _), .uncertain(let d, _), .notSent(let d, _):
            return d
        }
    }

    enum Tone { case success, caution, failure }

    var tone: Tone {
        switch self {
        case .confirmedOpen, .alreadyOpen: return .success
        case .acceptedUnconfirmed, .uncertain: return .caution
        case .rejected, .notSent: return .failure
        }
    }

    var title: String {
        switch self {
        case .confirmedOpen: return "\(door.title) door open"
        case .alreadyOpen: return "\(door.title) door is already open"
        case .acceptedUnconfirmed: return "Command accepted"
        case .rejected: return "Car refused"
        case .uncertain: return "Outcome unknown"
        case .notSent: return "Not sent"
        }
    }

    var detail: String {
        switch self {
        case .confirmedOpen: return "Your Tesla confirmed the door is unlatched."
        case .alreadyOpen: return "Nothing was sent."
        case .acceptedUnconfirmed:
            return "The car accepted the \(door.spokenName) command but has not reported the door as open. Check the door before trying again."
        case .rejected(_, let why): return why
        case .uncertain(_, let why):
            return "\(why) The command may or may not have reached the car. Check the door before trying again."
        case .notSent(_, let reason): return reason.message
        }
    }

    /// What Siri says.
    var spoken: String {
        switch self {
        case .confirmedOpen: return "The \(door.spokenName) is open."
        case .alreadyOpen: return "The \(door.spokenName) is already open."
        case .acceptedUnconfirmed: return "Your Tesla accepted the command, but hasn't confirmed the \(door.spokenName) is open."
        case .rejected(_, let why): return "Your Tesla refused. \(why)"
        case .uncertain(_, let why): return "I'm not sure the \(door.spokenName) opened. \(why) Please check the door."
        case .notSent(_, let reason): return "Nothing was sent. \(reason.message)"
        }
    }
}

/// Progress stages for UI feedback.
enum DoorCommandStage: Equatable, Sendable {
    case connecting, securing, checkingPark, wakingCar, sending, confirming

    var label: String {
        switch self {
        case .connecting: return "Connecting"
        case .securing: return "Securing session"
        case .checkingPark: return "Checking Park"
        case .wakingCar: return "Waking car"
        case .sending: return "Unlatching"
        case .confirming: return "Confirming"
        }
    }
}
