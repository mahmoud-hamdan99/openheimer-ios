import Foundation

// Field numbers: teslamotors/vehicle-command pkg/protocol/protobuf/car_server.proto and
// vehicle.proto (Apache-2.0). Openheimer only reads the drive state (gear) for its Park check.

enum CarServer {
    enum ShiftState: Int, Sendable, CustomStringConvertible {
        case invalid = 1, park = 2, reverse = 3, neutral = 4, drive = 5, sna = 6

        var description: String {
            switch self {
            case .invalid: return "Invalid"
            case .park: return "P"
            case .reverse: return "R"
            case .neutral: return "N"
            case .drive: return "D"
            case .sna: return "SNA"
            }
        }
    }

    struct DriveState: Equatable, Sendable {
        /// nil when the vehicle did not report a gear at all.
        var shiftState: ShiftState?
        /// Vehicle speed if reported (DriveState.speed = 102, optional).
        var speed: UInt32?
    }

    /// Action { vehicleAction = 2 { getVehicleData = 1 { getDriveState = 4 {} } } }
    static func getDriveStateRequest() -> Data {
        var getVehicleData = ProtoWriter()
        getVehicleData.message(4, Data())
        var vehicleAction = ProtoWriter()
        vehicleAction.message(1, getVehicleData.data)
        var action = ProtoWriter()
        action.message(2, vehicleAction.data)
        return action.data
    }

    enum ResponseError: Error, Equatable {
        case actionFailed(String)
        case missingVehicleData
    }

    /// Parses CarServer.Response { actionStatus = 1 { result = 1, result_reason = 2 { plain_text = 1 } },
    /// vehicleData = 2 { drive_state = 5 { shift_state = 1 { oneof Void Invalid=1..SNA=6 }, speed = 102 } } }
    static func parseDriveState(_ raw: Data) throws -> DriveState {
        let response = try ProtoFields(raw)
        if let status = try response.message(1), status.uint32(1) != 0 {
            let reason = try status.message(2)?.bytes(1).flatMap { String(data: $0, encoding: .utf8) }
            throw ResponseError.actionFailed(reason ?? "unspecified")
        }
        guard let vehicleData = try response.message(2) else { throw ResponseError.missingVehicleData }
        guard let drive = try vehicleData.message(5) else { return DriveState(shiftState: nil, speed: nil) }
        var shift: ShiftState?
        if let s = try drive.message(1), let which = s.oneofCase(Set(1...6)) {
            shift = ShiftState(rawValue: which)
        }
        let speed = drive.varint(102).map { UInt32(truncatingIfNeeded: $0) }
        return DriveState(shiftState: shift, speed: speed)
    }
}
