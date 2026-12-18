import Foundation

/// The paired vehicle. Stored in the Keychain (the VIN identifies the car and its owner, so it
/// is treated as personal data, never written to UserDefaults or logs).
struct VehicleProfile: Codable, Equatable, Sendable {
    var vin: String
    var steeringSide: SteeringSide
    var nickname: String
    var pairedAt: Date
    var keyStorage: KeyStorage
    /// CoreBluetooth peripheral identifier learnt during pairing. Needed for background (Siri)
    /// connections because iOS does not deliver name-based scan results to background apps.
    var peripheralID: UUID?
}

enum ProfileStore {
    private static let account = "vehicle-profile.v1"

    static func load() -> VehicleProfile? {
        guard let data = try? Keychain.get(account: account) else { return nil }
        return try? JSONDecoder().decode(VehicleProfile.self, from: data)
    }

    static func save(_ profile: VehicleProfile) throws {
        try Keychain.set(try JSONEncoder().encode(profile), account: account)
    }

    static func delete() {
        Keychain.delete(account: account)
    }
}

/// Non-sensitive preferences (safe for UserDefaults).
enum Preferences {
    private static let defaults = UserDefaults.standard

    /// When the car reports the gear as "Invalid"/"SNA" (typical when parked and idle), allow the
    /// unlatch only if the car also reports zero speed or no speed. Off by default: by default a
    /// door is only unlatched when the car explicitly reports P.
    static var acceptInactiveGearWhenStationary: Bool {
        get { defaults.bool(forKey: "acceptInactiveGearWhenStationary") }
        set { defaults.set(newValue, forKey: "acceptInactiveGearWhenStationary") }
    }

    static var hapticsEnabled: Bool {
        get { defaults.object(forKey: "hapticsEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "hapticsEnabled") }
    }
}
