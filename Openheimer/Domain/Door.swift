import CryptoKit
import Foundation

/// Which side the steering wheel is on. Tesla's protocol names doors by driver/passenger, so this
/// is required to translate a physical left/right door into the correct protocol field.
enum SteeringSide: String, Codable, CaseIterable, Sendable {
    case left    // left-hand drive: North America, continental Europe, China, …
    case right   // right-hand drive: UK, Ireland, Australia, New Zealand, Japan, …

    var title: String {
        switch self {
        case .left: return "Left-hand drive"
        case .right: return "Right-hand drive"
        }
    }

    var detail: String {
        switch self {
        case .left: return "Steering wheel on the left (US, Canada, EU, China)"
        case .right: return "Steering wheel on the right (UK, AU, NZ, JP, IE)"
        }
    }
}

/// One of the four physical doors, named as seen from the driver's seat looking forward.
enum Door: String, CaseIterable, Codable, Identifiable, Sendable {
    case frontLeft, frontRight, rearLeft, rearRight

    var id: String { rawValue }

    var title: String {
        switch self {
        case .frontLeft: return "Front Left"
        case .frontRight: return "Front Right"
        case .rearLeft: return "Rear Left"
        case .rearRight: return "Rear Right"
        }
    }

    var spokenName: String { title.lowercased() + " door" }

    var isLeft: Bool { self == .frontLeft || self == .rearLeft }
    var isFront: Bool { self == .frontLeft || self == .frontRight }

    /// The single ClosureMoveRequest field this door maps to. This is the *only* place a
    /// physical door is translated into a protocol field; unit tests cover all 8 combinations.
    func closureField(for steering: SteeringSide) -> VCSEC.ClosureField {
        switch (self, steering) {
        case (.frontLeft, .left): return .frontDriverDoor
        case (.frontRight, .left): return .frontPassengerDoor
        case (.rearLeft, .left): return .rearDriverDoor
        case (.rearRight, .left): return .rearPassengerDoor
        case (.frontLeft, .right): return .frontPassengerDoor
        case (.frontRight, .right): return .frontDriverDoor
        case (.rearLeft, .right): return .rearPassengerDoor
        case (.rearRight, .right): return .rearDriverDoor
        }
    }
}

/// Vehicle Identification Number helpers.
enum VIN {
    /// 17 characters, digits and capital letters excluding I, O and Q (ISO 3779).
    static func normalize(_ raw: String) -> String? {
        let vin = raw.uppercased().filter { !$0.isWhitespace }
        guard vin.count == 17 else { return nil }
        let allowed = Set("ABCDEFGHJKLMNPRSTUVWXYZ0123456789")
        guard vin.allSatisfy({ allowed.contains($0) }) else { return nil }
        return vin
    }

    /// BLE advertisement local name: "S" + lowercase hex(SHA1(VIN)[:8]) + "C" (protocol.md "BLE").
    static func bleLocalName(_ vin: String) -> String {
        let digest = Data(Insecure.SHA1.hash(data: Data(vin.utf8)))
        return "S" + digest.prefix(8).hex + "C"
    }

    /// Masked form for display/logs: only the last 6 characters (the serial number) are shown.
    static func masked(_ vin: String) -> String {
        String(repeating: "•", count: max(0, vin.count - 6)) + vin.suffix(6)
    }
}
