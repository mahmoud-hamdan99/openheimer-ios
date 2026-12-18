import Foundation

/// Drives the official Tesla BLE key-pairing procedure (vehicle-command `add-key-request`):
/// 1. Generate a P-256 key in the Secure Enclave.
/// 2. Connect to the car over BLE (found by its VIN-derived local name).
/// 3. Send an add-key whitelist request.
/// 4. The owner taps their Tesla key card on the centre console and approves on the touchscreen.
/// 5. Poll a VCSEC handshake until the car accepts the key.
@MainActor
final class PairingModel: ObservableObject {
    enum Step: Equatable {
        case details
        case preparingKey
        case searching
        case requesting
        case waitingForTap(secondsLeft: Int)
        case success
        case failed(String)
    }

    @Published var vinInput = ""
    @Published var steeringSide: SteeringSide = .left
    @Published var nickname = "Model Y"
    @Published var role: VCSEC.KeyRole = .driver
    @Published private(set) var step: Step = .details

    private var task: Task<Void, Never>?
    private var link: VehicleLink?
    static let approvalWindow: TimeInterval = 120

    var normalizedVIN: String? { VIN.normalize(vinInput) }

    var vinHint: String? {
        let trimmed = vinInput.filter { !$0.isWhitespace }
        guard !trimmed.isEmpty else { return nil }
        if trimmed.count != 17 { return "\(trimmed.count)/17 characters" }
        if normalizedVIN == nil { return "VINs never contain I, O or Q" }
        return nil
    }

    func start() {
        guard let vin = normalizedVIN, task == nil else { return }
        task = Task { await run(vin: vin) }
    }

    func cancel() {
        task?.cancel()
        task = nil
        if let link { Task { await link.disconnect() } }
        link = nil
        step = .details
    }

    private func run(vin: String) async {
        defer { task = nil }
        do {
            step = .preparingKey
            let key: (key: VehicleKeyAgreement, storage: KeyStorage)
            // Reuse a key from an interrupted attempt so a card tap already given isn't wasted.
            if VehicleController.shared.profile == nil, let existing = try KeyStore.load() {
                key = existing
            } else {
                key = try KeyStore.create()
            }

            step = .searching
            let link = VehicleController.shared.pairingLink(vin: vin, key: key.key)
            self.link = link
            let peripheral = try await link.connect(knownPeripheral: nil, timeout: 25)
            try Task.checkCancellation()

            // Already enrolled (e.g. re-installing after a reset)?
            if await handshakeSucceeds(link) {
                finish(vin: vin, storage: key.storage, peripheral: peripheral, link: link)
                return
            }

            step = .requesting
            try await link.sendAddKeyRequest(role: role)
            DiagnosticsLog.shared.record(.info, "Add-key request sent (role: \(role == .owner ? "owner" : "driver")).")

            let deadline = Date().addingTimeInterval(Self.approvalWindow)
            while Date() < deadline {
                try Task.checkCancellation()
                step = .waitingForTap(secondsLeft: Int(deadline.timeIntervalSinceNow.rounded()))
                try await Task.sleep(nanoseconds: 3_000_000_000)
                if await !link.isConnected {
                    _ = try await link.connect(knownPeripheral: peripheral, timeout: 10)
                }
                if await handshakeSucceeds(link) {
                    finish(vin: vin, storage: key.storage, peripheral: peripheral, link: link)
                    return
                }
            }
            await link.disconnect()
            step = .failed("The car didn't approve the key within two minutes. Tap your key card on the console, approve on the screen, and try again.")
        } catch is CancellationError {
            step = .details
        } catch TransportError.bluetoothUnavailable(let state) {
            step = .failed(BlockedReason.bluetooth(state).message)
        } catch TransportError.vehicleNotFound, TransportError.timedOut {
            step = .failed("Couldn't find a Tesla with this VIN nearby. Check the VIN, stand next to the car, and make sure the Tesla app isn't hogging the connection.")
        } catch KeyStore.KeyStoreError.secureEnclaveUnavailable {
            step = .failed("This iPhone's Secure Enclave is unavailable, so a key can't be created safely.")
        } catch {
            step = .failed("Pairing failed: \(error.localizedDescription)")
        }
    }

    private func handshakeSucceeds(_ link: VehicleLink) async -> Bool {
        do {
            try await link.startSession(.vehicleSecurity)
            return true
        } catch {
            return false
        }
    }

    private func finish(vin: String, storage: KeyStorage, peripheral: UUID, link: VehicleLink) {
        let profile = VehicleProfile(vin: vin, steeringSide: steeringSide,
                                     nickname: nickname.trimmingCharacters(in: .whitespaces).isEmpty ? "Model Y" : nickname,
                                     pairedAt: Date(), keyStorage: storage, peripheralID: peripheral)
        Task { await link.disconnect() }
        self.link = nil
        DiagnosticsLog.shared.record(.info, "Paired with vehicle \(VIN.masked(vin)).")
        step = .success
        VehicleController.shared.completePairing(profile)
    }
}
