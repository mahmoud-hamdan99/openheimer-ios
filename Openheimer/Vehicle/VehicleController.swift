import Foundation
import SwiftUI

enum ConnectionState: Equatable {
    case idle, connecting, connected, unreachable
}

/// Main-actor façade used by the UI and by the App Intents. Owns the shared Bluetooth transport,
/// the protocol link and the door command service.
///
/// Invariant: this type never sends a state-changing command on its own initiative. Launching,
/// foregrounding, reconnecting and status refreshes only ever *read* the VCSEC status.
@MainActor
final class VehicleController: ObservableObject {
    static let shared = VehicleController()

    @Published private(set) var profile: VehicleProfile?
    @Published private(set) var bluetooth: BluetoothAvailability = .unknown
    @Published private(set) var connection: ConnectionState = .idle
    @Published private(set) var status: VCSEC.VehicleStatus?
    @Published private(set) var statusUpdatedAt: Date?
    @Published private(set) var activeDoor: Door?
    @Published private(set) var stage: DoorCommandStage?
    @Published private(set) var lastOutcome: DoorOutcome?
    @Published var selectedDoor: Door?

    private var transport: BLETransport?
    private var link: VehicleLink?
    private var linkVIN: String?
    private var idleDisconnect: Task<Void, Never>?
    private var refreshing = false

    private lazy var service = DoorCommandService(
        channel: { [weak self] in
            guard let self else { throw LinkError.notConnected }
            return try await self.commandChannel()
        },
        profile: { [weak self] in await self?.profile })

    private init() {
        profile = ProfileStore.load()
    }

    var isPaired: Bool { profile != nil }

    /// Idle time after which the BLE link is dropped. VCSEC only supports ~3 simultaneous BLE
    /// connections shared with key fobs and phone keys, so Openheimer never camps on one.
    static let idleTimeout: TimeInterval = 30

    // MARK: Transport / link

    /// Created lazily: the first creation triggers the iOS Bluetooth permission prompt.
    func ensureTransport() -> BLETransport {
        if let transport { return transport }
        let t = BLETransport(availabilityObserver: { state in
            Task { @MainActor in VehicleController.shared.bluetoothChanged(state) }
        })
        transport = t
        return t
    }

    private func bluetoothChanged(_ state: BluetoothAvailability) {
        bluetooth = state
        if state != .poweredOn { connection = .idle }
    }

    private func currentLink() throws -> VehicleLink {
        guard let profile else { throw LinkError.notConnected }
        if let link, linkVIN == profile.vin { return link }
        guard let loaded = try KeyStore.load() else { throw KeyStore.KeyStoreError.corruptKey }
        let newLink = VehicleLink(transport: ensureTransport(), key: loaded.key, vin: profile.vin)
        link = newLink
        linkVIN = profile.vin
        Task { await newLink.setDisconnectObserver { Task { @MainActor in VehicleController.shared.linkDidDrop() } } }
        return newLink
    }

    private func commandChannel() async throws -> VehicleChannel {
        let link = try currentLink()
        connection = (await link.isConnected) ? .connected : .connecting
        return link
    }

    private func linkDidDrop() {
        if activeDoor == nil { connection = .idle }
    }

    /// Builds a link for pairing (no saved profile yet).
    func pairingLink(vin: String, key: VehicleKeyAgreement) -> VehicleLink {
        VehicleLink(transport: ensureTransport(), key: key, vin: vin)
    }

    // MARK: Status (read-only)

    /// Reads VCSEC status. Never wakes the car and never sends a command.
    func refreshStatus() async {
        guard let profile, !refreshing, activeDoor == nil else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            let link = try currentLink()
            if await !link.isConnected {
                connection = .connecting
                let id = try await link.connect(knownPeripheral: profile.peripheralID, timeout: 8)
                rememberPeripheral(id)
            }
            connection = .connected
            status = try await link.vcsecStatus(timeout: 4)
            statusUpdatedAt = Date()
        } catch TransportError.bluetoothUnavailable(let state) {
            bluetooth = state
            connection = .idle
        } catch {
            connection = .unreachable
        }
        scheduleIdleDisconnect()
    }

    private func rememberPeripheral(_ id: UUID) {
        guard var p = profile, p.peripheralID != id else { return }
        p.peripheralID = id
        try? ProfileStore.save(p)
        profile = p
    }

    func scheduleIdleDisconnect(after delay: TimeInterval = VehicleController.idleTimeout) {
        idleDisconnect?.cancel()
        idleDisconnect = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.disconnectIfIdle()
        }
    }

    func disconnectIfIdle() async {
        guard activeDoor == nil, let link else { return }
        await link.disconnect()
        connection = .idle
    }

    // MARK: Door commands

    func visual(for door: Door) -> DoorVisual {
        if activeDoor == door { return .busy }
        guard let profile, let status else { return .unknown }
        let state = status.closures.state(of: door.closureField(for: profile.steeringSide))
        switch state {
        case .open, .ajar, .opening: return .open
        case .closed, .closing: return .closed
        case .unknown, .failedUnlatch: return .unknown
        }
    }

    var doorVisuals: [Door: DoorVisual] {
        Dictionary(uniqueKeysWithValues: Door.allCases.map { ($0, visual(for: $0)) })
    }

    /// Runs a deliberate door command. `budget` bounds the whole operation.
    @discardableResult
    func open(_ door: Door, budget: TimeInterval = 28, disconnectAfter: Bool = false) async -> DoorOutcome {
        guard activeDoor == nil else { return .notSent(door, .anotherCommandInProgress) }
        idleDisconnect?.cancel()
        activeDoor = door
        stage = .connecting
        let outcome = await service.open(door, deadline: Date().addingTimeInterval(budget)) { stage in
            Task { @MainActor in VehicleController.shared.stage = stage }
        }
        if let link, await link.isConnected {
            connection = .connected
            if let id = try? await link.connect(knownPeripheral: nil, timeout: 1) { rememberPeripheral(id) }
            if let fresh = try? await link.vcsecStatus(timeout: 2) {
                status = fresh
                statusUpdatedAt = Date()
            }
        } else if case .notSent(_, .vehicleUnreachable) = outcome {
            connection = .unreachable
        }
        activeDoor = nil
        stage = nil
        lastOutcome = outcome
        if disconnectAfter { await disconnectIfIdle() } else { scheduleIdleDisconnect() }
        return outcome
    }

    func dismissOutcome() { lastOutcome = nil }

    // MARK: Pairing lifecycle

    func completePairing(_ profile: VehicleProfile) {
        try? ProfileStore.save(profile)
        self.profile = profile
        link = nil
        linkVIN = nil
        status = nil
        lastOutcome = nil
    }

    func updateSteeringSide(_ side: SteeringSide) {
        guard var p = profile else { return }
        p.steeringSide = side
        try? ProfileStore.save(p)
        profile = p
    }

    /// Removes the key and vehicle record from this iPhone. (The key must also be removed from the
    /// car's Locks screen; a Driver key cannot delete itself from the vehicle.)
    func forgetVehicle() async {
        idleDisconnect?.cancel()
        if let link { await link.disconnect() }
        link = nil
        linkVIN = nil
        KeyStore.delete()
        ProfileStore.delete()
        profile = nil
        status = nil
        lastOutcome = nil
        selectedDoor = nil
        connection = .idle
    }
}
