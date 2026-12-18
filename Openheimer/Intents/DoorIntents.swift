import AppIntents
import Foundation

/// Error surfaced to Siri / Shortcuts. Throwing (rather than returning a cheerful dialog) makes
/// Shortcuts mark the run as failed, so automations never proceed on a failed door command.
struct DoorIntentError: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    var localizedStringResource: LocalizedStringResource { LocalizedStringResource(stringLiteral: message) }
}

/// Shared execution path for every door intent.
enum DoorIntentRunner {
    /// Siri gives an intent roughly 30 s. Keep a margin for speaking the result.
    static let budget: TimeInterval = 25

    @MainActor
    static func run(_ door: Door) async throws -> DoorOutcome {
        let controller = VehicleController.shared
        guard controller.isPaired else {
            throw DoorIntentError(message: "Openheimer isn't paired with your Tesla yet. Open the app to pair.")
        }
        let outcome = await controller.open(door, budget: budget, disconnectAfter: true)
        switch outcome {
        case .confirmedOpen, .alreadyOpen, .acceptedUnconfirmed:
            return outcome
        case .rejected, .uncertain, .notSent:
            throw DoorIntentError(message: outcome.spoken)
        }
    }

    static func confirmationDialog(_ door: Door) -> IntentDialog {
        IntentDialog(stringLiteral: "Open the \(door.spokenName)?")
    }
}

// MARK: - One intent per door

struct OpenFrontLeftDoorIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Front Left Door"
    static let description: IntentDescription? = IntentDescription("Unlatches your Tesla's front left door over Bluetooth after you confirm.",
                                               categoryName: "Doors")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await requestConfirmation(dialog: DoorIntentRunner.confirmationDialog(.frontLeft))
        let outcome = try await DoorIntentRunner.run(.frontLeft)
        return .result(dialog: IntentDialog(stringLiteral: outcome.spoken))
    }
}

struct OpenFrontRightDoorIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Front Right Door"
    static let description: IntentDescription? = IntentDescription("Unlatches your Tesla's front right door over Bluetooth after you confirm.",
                                               categoryName: "Doors")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await requestConfirmation(dialog: DoorIntentRunner.confirmationDialog(.frontRight))
        let outcome = try await DoorIntentRunner.run(.frontRight)
        return .result(dialog: IntentDialog(stringLiteral: outcome.spoken))
    }
}

struct OpenRearLeftDoorIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Rear Left Door"
    static let description: IntentDescription? = IntentDescription("Unlatches your Tesla's rear left door over Bluetooth after you confirm.",
                                               categoryName: "Doors")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await requestConfirmation(dialog: DoorIntentRunner.confirmationDialog(.rearLeft))
        let outcome = try await DoorIntentRunner.run(.rearLeft)
        return .result(dialog: IntentDialog(stringLiteral: outcome.spoken))
    }
}

struct OpenRearRightDoorIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Rear Right Door"
    static let description: IntentDescription? = IntentDescription("Unlatches your Tesla's rear right door over Bluetooth after you confirm.",
                                               categoryName: "Doors")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await requestConfirmation(dialog: DoorIntentRunner.confirmationDialog(.rearRight))
        let outcome = try await DoorIntentRunner.run(.rearRight)
        return .result(dialog: IntentDialog(stringLiteral: outcome.spoken))
    }
}

// MARK: - Parameterised intent (for building your own Shortcuts)

enum DoorAppEnum: String, AppEnum {
    case frontLeft, frontRight, rearLeft, rearRight

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Door"
    static let caseDisplayRepresentations: [DoorAppEnum: DisplayRepresentation] = [
        .frontLeft: "Front Left",
        .frontRight: "Front Right",
        .rearLeft: "Rear Left",
        .rearRight: "Rear Right",
    ]

    var door: Door {
        switch self {
        case .frontLeft: return .frontLeft
        case .frontRight: return .frontRight
        case .rearLeft: return .rearLeft
        case .rearRight: return .rearRight
        }
    }
}

struct OpenDoorIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Door"
    static let description: IntentDescription? = IntentDescription("Unlatches the chosen door of your Tesla over Bluetooth after you confirm.",
                                               categoryName: "Doors")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = false

    @Parameter(title: "Door", requestValueDialog: "Which door?")
    var door: DoorAppEnum

    static var parameterSummary: some ParameterSummary {
        Summary("Open the \(\.$door) door")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await requestConfirmation(dialog: DoorIntentRunner.confirmationDialog(door.door))
        let outcome = try await DoorIntentRunner.run(door.door)
        return .result(dialog: IntentDialog(stringLiteral: outcome.spoken))
    }
}

// MARK: - Read-only status

struct DoorStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Tesla Door Status"
    static let description: IntentDescription? = IntentDescription("Reads which doors are open. Sends no commands.", categoryName: "Doors")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let controller = VehicleController.shared
        guard let profile = controller.profile else {
            throw DoorIntentError(message: "Openheimer isn't paired with your Tesla yet.")
        }
        await controller.refreshStatus()
        defer { Task { await controller.disconnectIfIdle() } }
        guard let status = controller.status, controller.connection == .connected else {
            throw DoorIntentError(message: "Couldn't reach your Tesla over Bluetooth.")
        }
        let open = Door.allCases.filter { status.closures.state(of: $0.closureField(for: profile.steeringSide)).isOpen }
        let text = open.isEmpty
            ? "All four doors are closed."
            : "Open: " + open.map { $0.title.lowercased() }.joined(separator: ", ") + "."
        return .result(dialog: IntentDialog(stringLiteral: text))
    }
}

// MARK: - Siri phrases

/// Apple requires every App Shortcut phrase to contain the app name (\(.applicationName)).
/// For the exact phrase "Hey Siri, open the front left door", the user adds a personal shortcut
/// with that name in the Shortcuts app (guided in Settings › Siri & Shortcuts).
struct OpenheimerShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenFrontLeftDoorIntent(), phrases: [
            "Open the front left door with \(.applicationName)",
            "\(.applicationName) open the front left door",
            "Open front left door in \(.applicationName)",
        ], shortTitle: "Front Left Door", systemImageName: "door.left.hand.open")
        AppShortcut(intent: OpenFrontRightDoorIntent(), phrases: [
            "Open the front right door with \(.applicationName)",
            "\(.applicationName) open the front right door",
            "Open front right door in \(.applicationName)",
        ], shortTitle: "Front Right Door", systemImageName: "door.right.hand.open")
        AppShortcut(intent: OpenRearLeftDoorIntent(), phrases: [
            "Open the rear left door with \(.applicationName)",
            "\(.applicationName) open the rear left door",
            "Open rear left door in \(.applicationName)",
        ], shortTitle: "Rear Left Door", systemImageName: "door.left.hand.open")
        AppShortcut(intent: OpenRearRightDoorIntent(), phrases: [
            "Open the rear right door with \(.applicationName)",
            "\(.applicationName) open the rear right door",
            "Open rear right door in \(.applicationName)",
        ], shortTitle: "Rear Right Door", systemImageName: "door.right.hand.open")
        AppShortcut(intent: DoorStatusIntent(), phrases: [
            "Check my doors with \(.applicationName)",
            "\(.applicationName) door status",
        ], shortTitle: "Door Status", systemImageName: "car.side")
    }

    static let shortcutTileColor: ShortcutTileColor = .orange
}
