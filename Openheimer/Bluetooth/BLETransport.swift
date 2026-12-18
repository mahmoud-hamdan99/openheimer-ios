import CoreBluetooth
import Foundation

/// User-facing Bluetooth availability.
enum BluetoothAvailability: Equatable, Sendable {
    case unknown, poweredOn, poweredOff, unauthorized, unsupported, resetting
}

enum TransportError: Error, Equatable {
    case bluetoothUnavailable(BluetoothAvailability)
    case vehicleNotFound
    case connectionFailed
    case serviceNotFound
    case notConnected
    case writeFailed
    case timedOut
    case disconnected
}

/// Abstract link to the vehicle so the protocol and safety logic can be tested without radios.
protocol VehicleTransport: AnyObject, Sendable {
    /// Connects to the vehicle advertising `localName`. Returns the peripheral identifier so it can
    /// be remembered for background (Siri) connections, where name-based scanning is unavailable.
    func connect(localName: String, knownPeripheral: UUID?, timeout: TimeInterval) async throws -> UUID
    func send(_ message: Data) async throws
    func disconnect() async
    var isConnected: Bool { get }
    /// Called on an arbitrary queue with each complete, de-framed message from the vehicle.
    func setReceiveHandler(_ handler: @escaping @Sendable (Data) -> Void)
    /// Called when an established link drops.
    func setDisconnectHandler(_ handler: @escaping @Sendable () -> Void)
}

/// CoreBluetooth implementation of the Tesla vehicle BLE link.
final class BLETransport: NSObject, VehicleTransport, @unchecked Sendable {
    static let serviceUUID = CBUUID(string: "00000211-B2D1-43F0-9B88-960CEBF8B91E")
    static let toVehicleUUID = CBUUID(string: "00000212-B2D1-43F0-9B88-960CEBF8B91E")
    static let fromVehicleUUID = CBUUID(string: "00000213-B2D1-43F0-9B88-960CEBF8B91E")

    // All mutable state below is only touched on `queue`.
    private let queue = DispatchQueue(label: "app.openheimer.ble", qos: .userInitiated)
    private var central: CBCentralManager!
    private var availability: BluetoothAvailability = .unknown
    private var availabilityWaiters: [(BluetoothAvailability) -> Void] = []
    private var availabilityObserver: (@Sendable (BluetoothAvailability) -> Void)?

    private var targetLocalName: String?
    private var candidates: [UUID: CBPeripheral] = [:]
    private var peripheral: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var readCharacteristic: CBCharacteristic?
    private var connectContinuation: CheckedContinuation<UUID, Error>?
    private var writeContinuation: CheckedContinuation<Void, Error>?
    private var reassembler = MessageFramer.Reassembler()
    private var receiveHandler: (@Sendable (Data) -> Void)?
    private var disconnectHandler: (@Sendable () -> Void)?
    private var ready = false
    private var operationToken = 0

    init(availabilityObserver: (@Sendable (BluetoothAvailability) -> Void)? = nil) {
        super.init()
        self.availabilityObserver = availabilityObserver
        // Creating the manager triggers the Bluetooth permission prompt on first use; the app only
        // constructs the transport after onboarding explains why Bluetooth is needed.
        queue.sync {
            central = CBCentralManager(delegate: self, queue: queue,
                                       options: [CBCentralManagerOptionShowPowerAlertKey: true])
        }
    }

    var isConnected: Bool { queue.sync { ready } }

    var currentAvailability: BluetoothAvailability { queue.sync { availability } }

    func setReceiveHandler(_ handler: @escaping @Sendable (Data) -> Void) {
        queue.async { self.receiveHandler = handler }
    }

    func setDisconnectHandler(_ handler: @escaping @Sendable () -> Void) {
        queue.async { self.disconnectHandler = handler }
    }

    // MARK: Availability

    private func waitForPoweredOn(timeout: TimeInterval) async throws {
        let state: BluetoothAvailability = await withCheckedContinuation { continuation in
            queue.async {
                if self.availability != .unknown && self.availability != .resetting {
                    continuation.resume(returning: self.availability)
                    return
                }
                var resumed = false
                let finish: (BluetoothAvailability) -> Void = { state in
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume(returning: state)
                }
                self.availabilityWaiters.append(finish)
                self.queue.asyncAfter(deadline: .now() + timeout) { finish(self.availability) }
            }
        }
        guard state == .poweredOn else { throw TransportError.bluetoothUnavailable(state) }
    }

    // MARK: Connect

    func connect(localName: String, knownPeripheral: UUID?, timeout: TimeInterval) async throws -> UUID {
        try await waitForPoweredOn(timeout: min(3, timeout))
        if isConnected, let id = queue.sync(execute: { peripheral?.identifier }) { return id }

        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UUID, Error>) in
            queue.async {
                self.failPendingConnect(with: TransportError.connectionFailed)   // never leak a waiter
                self.resetLink()
                self.operationToken += 1
                let token = self.operationToken
                self.connectContinuation = continuation
                self.targetLocalName = localName

                // 1. Direct connect to the remembered peripheral (works in the background).
                if let id = knownPeripheral,
                   let known = self.central.retrievePeripherals(withIdentifiers: [id]).first {
                    self.candidates[known.identifier] = known
                    known.delegate = self
                    self.central.connect(known, options: nil)
                }
                // 2. Already-connected system peripherals exposing the vehicle service.
                for p in self.central.retrieveConnectedPeripherals(withServices: [Self.serviceUUID])
                where self.candidates[p.identifier] == nil {
                    self.candidates[p.identifier] = p
                    p.delegate = self
                    self.central.connect(p, options: nil)
                }
                // 3. Scan by advertised local name. Tesla vehicles do not reliably advertise the
                //    service UUID, so this needs an unfiltered scan, which iOS only honours while the
                //    app is in the foreground. Background runs rely on (1).
                self.central.scanForPeripherals(withServices: nil, options: [
                    CBCentralManagerScanOptionAllowDuplicatesKey: false,
                ])

                self.queue.asyncAfter(deadline: .now() + timeout) {
                    guard token == self.operationToken, self.connectContinuation != nil else { return }
                    let error: TransportError = self.candidates.isEmpty ? .vehicleNotFound : .timedOut
                    self.failPendingConnect(with: error)
                    self.resetLink()
                }
            }
        }
    }

    // MARK: Send

    func send(_ message: Data) async throws {
        let framed = try MessageFramer.frame(message)
        let (characteristic, chunkSize): (CBCharacteristic, Int) = try queue.sync {
            guard ready, let p = peripheral, let c = writeCharacteristic else { throw TransportError.notConnected }
            // ATT payload (MTU - 3); each chunk is written *with response*, as vehicle-command does.
            return (c, max(20, p.maximumWriteValueLength(for: .withoutResponse)))
        }
        for chunk in try MessageFramer.chunks(of: framed, size: chunkSize) {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                queue.async {
                    guard self.ready, let p = self.peripheral else {
                        continuation.resume(throwing: TransportError.notConnected)
                        return
                    }
                    self.operationToken += 1
                    let token = self.operationToken
                    self.writeContinuation = continuation
                    p.writeValue(chunk, for: characteristic, type: .withResponse)
                    self.queue.asyncAfter(deadline: .now() + 3) {
                        guard token == self.operationToken, let pending = self.writeContinuation else { return }
                        self.writeContinuation = nil
                        pending.resume(throwing: TransportError.timedOut)
                    }
                }
            }
        }
    }

    // MARK: Disconnect

    func disconnect() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                self.failPendingConnect(with: TransportError.disconnected)
                self.resetLink()
                continuation.resume()
            }
        }
    }

    /// Must be called on `queue`.
    private func resetLink() {
        if central.isScanning { central.stopScan() }
        for p in candidates.values { central.cancelPeripheralConnection(p) }
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        candidates.removeAll()
        peripheral = nil
        writeCharacteristic = nil
        readCharacteristic = nil
        ready = false
        reassembler.reset()
        if let pending = writeContinuation {
            writeContinuation = nil
            pending.resume(throwing: TransportError.disconnected)
        }
    }

    /// Must be called on `queue`.
    private func failPendingConnect(with error: Error) {
        if let pending = connectContinuation {
            connectContinuation = nil
            pending.resume(throwing: error)
        }
    }

    /// Must be called on `queue`.
    private func completeConnect() {
        guard let p = peripheral, writeCharacteristic != nil, readCharacteristic != nil else { return }
        ready = true
        if let pending = connectContinuation {
            connectContinuation = nil
            pending.resume(returning: p.identifier)
        }
    }
}

// MARK: - CBCentralManagerDelegate

extension BLETransport: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state: BluetoothAvailability
        switch central.state {
        case .poweredOn: state = .poweredOn
        case .poweredOff: state = .poweredOff
        case .unauthorized: state = .unauthorized
        case .unsupported: state = .unsupported
        case .resetting: state = .resetting
        default: state = .unknown
        }
        availability = state
        if state != .unknown && state != .resetting {
            let waiters = availabilityWaiters
            availabilityWaiters.removeAll()
            waiters.forEach { $0(state) }
        }
        if state != .poweredOn {
            let wasReady = ready
            failPendingConnect(with: TransportError.bluetoothUnavailable(state))
            resetLink()
            if wasReady { disconnectHandler?() }
        }
        availabilityObserver?(state)
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard connectContinuation != nil, let target = targetLocalName else { return }
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        guard name == target, candidates[peripheral.identifier] == nil else { return }
        candidates[peripheral.identifier] = peripheral
        peripheral.delegate = self
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard connectContinuation != nil, self.peripheral == nil, candidates[peripheral.identifier] != nil else {
            central.cancelPeripheralConnection(peripheral)
            return
        }
        // First candidate wins; drop the rest.
        self.peripheral = peripheral
        if central.isScanning { central.stopScan() }
        for (id, other) in candidates where id != peripheral.identifier {
            central.cancelPeripheralConnection(other)
        }
        candidates = [peripheral.identifier: peripheral]
        peripheral.discoverServices([Self.serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        candidates[peripheral.identifier] = nil
        if self.peripheral?.identifier == peripheral.identifier {
            failPendingConnect(with: TransportError.connectionFailed)
            resetLink()
        }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        guard self.peripheral?.identifier == peripheral.identifier else {
            candidates[peripheral.identifier] = nil
            return
        }
        let wasReady = ready
        failPendingConnect(with: TransportError.connectionFailed)
        resetLink()
        if wasReady { disconnectHandler?() }
    }
}

// MARK: - CBPeripheralDelegate

extension BLETransport: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral == self.peripheral else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            failPendingConnect(with: TransportError.serviceNotFound)
            resetLink()
            return
        }
        peripheral.discoverCharacteristics([Self.toVehicleUUID, Self.fromVehicleUUID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral == self.peripheral else { return }
        let chars = service.characteristics ?? []
        guard error == nil,
              let tx = chars.first(where: { $0.uuid == Self.toVehicleUUID }),
              let rx = chars.first(where: { $0.uuid == Self.fromVehicleUUID }) else {
            failPendingConnect(with: TransportError.serviceNotFound)
            resetLink()
            return
        }
        writeCharacteristic = tx
        readCharacteristic = rx
        peripheral.setNotifyValue(true, for: rx)   // the vehicle uses indications; iOS picks the mode
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard peripheral == self.peripheral, characteristic.uuid == Self.fromVehicleUUID else { return }
        if error != nil || !characteristic.isNotifying {
            failPendingConnect(with: TransportError.serviceNotFound)
            resetLink()
            return
        }
        completeConnect()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral == self.peripheral, characteristic.uuid == Self.fromVehicleUUID,
              error == nil, let value = characteristic.value else { return }
        for message in reassembler.ingest(value) {
            receiveHandler?(message)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let pending = writeContinuation else { return }
        writeContinuation = nil
        if error != nil { pending.resume(throwing: TransportError.writeFailed) } else { pending.resume() }
    }
}
