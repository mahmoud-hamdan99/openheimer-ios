import Foundation

enum LinkError: Error, Equatable {
    case notConnected
    case noSession(Domain)
    case keyNotPaired
    case timedOut
    case disconnected
    case busy
    case protocolFault(MessageFault?, raw: UInt32)
    case vehicleError(VCSEC.GenericError?, raw: UInt32)
    case unauthenticatedResponse
    case malformedResponse
    case handshakeFailed
}

/// The outcome of an authenticated VCSEC request.
struct VCSECReply: Sendable {
    let message: VCSEC.FromVCSEC
    /// True when the reply was decrypted with the session key (firmware 2024.38+). An
    /// unauthenticated reply could have been forged by a nearby radio.
    let authenticated: Bool
}

/// Speaks the Tesla vehicle-command protocol over a `VehicleTransport`.
///
/// Responsibilities: routing (per-request 16-byte routing addresses, request UUIDs), handshakes,
/// command encryption, response decryption and anti-replay, and VCSEC multi-reply semantics.
/// It never decides *whether* a command should be sent — that is `DoorCommandService`'s job.
actor VehicleLink {
    struct Incoming: Sendable {
        let message: RoutableMessage
        /// Decrypted application payload, or the plaintext payload if the reply was not encrypted.
        let payload: Data?
        let authenticated: Bool
    }

    private struct Pending {
        let domain: Domain
        let uuid: Data
        let requestHash: Data?
        let sentAt: Date
        var window = SlidingWindow()
        var queue: [Incoming] = []
        var waiter: CheckedContinuation<Incoming, Error>?
        var waiterToken: UUID?
    }

    static let maxHandshakeLatency: TimeInterval = 4   // vehicle-command ble.go maxLatency

    let vin: String
    private let transport: VehicleTransport
    private let key: VehicleKeyAgreement
    private var sessions: [Domain: DomainSession] = [:]
    private var pending: [Data: Pending] = [:]
    private var inboxTask: Task<Void, Never>?
    private let inbox: AsyncStream<Data>
    private let inboxContinuation: AsyncStream<Data>.Continuation
    private var onDisconnect: (@Sendable () -> Void)?

    init(transport: VehicleTransport, key: VehicleKeyAgreement, vin: String) {
        self.transport = transport
        self.key = key
        self.vin = vin
        var continuation: AsyncStream<Data>.Continuation!
        inbox = AsyncStream(bufferingPolicy: .bufferingNewest(64)) { continuation = $0 }
        inboxContinuation = continuation
    }

    /// Routes the shared transport's traffic to this link. Called on every connect so that the
    /// most recently used link (pairing or normal use) owns the transport.
    private func claimTransport() {
        let sink = inboxContinuation
        // The transport delivers on its own queue; the stream preserves arrival order.
        transport.setReceiveHandler { data in sink.yield(data) }
        transport.setDisconnectHandler { [weak self] in
            Task { await self?.linkDropped() }
        }
    }

    func setDisconnectObserver(_ observer: @escaping @Sendable () -> Void) {
        onDisconnect = observer
    }

    var isConnected: Bool { transport.isConnected }

    func hasSession(_ domain: Domain) -> Bool { sessions[domain] != nil }

    // MARK: Connection

    func connect(knownPeripheral: UUID?, timeout: TimeInterval) async throws -> UUID {
        startInboxIfNeeded()
        claimTransport()
        return try await transport.connect(localName: VIN.bleLocalName(vin),
                                           knownPeripheral: knownPeripheral, timeout: timeout)
    }

    func disconnect() async {
        await transport.disconnect()
        linkDropped()
    }

    private func linkDropped() {
        sessions.removeAll()
        for (address, var p) in pending {
            if let waiter = p.waiter {
                p.waiter = nil
                waiter.resume(throwing: LinkError.disconnected)
            }
            pending[address] = nil
        }
        onDisconnect?()
    }

    private func startInboxIfNeeded() {
        guard inboxTask == nil else { return }
        let stream = inbox
        inboxTask = Task { [weak self] in
            for await raw in stream {
                await self?.handleIncoming(raw)
            }
        }
    }

    // MARK: Incoming routing (mirrors internal/dispatcher/dispatcher.go `process`)

    private func handleIncoming(_ raw: Data) {
        guard let message = try? RoutableMessage(decoding: raw) else { return }   // e.g. raw pairing replies
        guard let domain = message.from?.domain else { return }
        guard let address = message.to?.routingAddress, address.count == 16,
              var request = pending[address], request.domain == domain else { return }
        if domain != .vehicleSecurity {
            // Infotainment echoes the request UUID; VCSEC routes by address only.
            guard message.requestUUID == request.uuid else { return }
        }

        // A vehicle may attach fresh, authenticated session info to a sync error.
        if case .sessionInfo(let info)? = message.payload, var session = sessions[domain],
           case .sessionInfoTag(let tag)? = message.signatureData?.kind,
           Date().timeIntervalSince(request.sentAt) <= Self.maxHandshakeLatency {
            if (try? session.update(encodedSessionInfo: info, tag: tag, challenge: message.requestUUID)) != nil {
                sessions[domain] = session
            }
        }

        var payload = message.protobufPayload
        var authenticated = false
        if case .aesGCMResponse? = message.signatureData?.kind {
            guard let session = sessions[domain], let requestHash = request.requestHash else { return }
            do {
                payload = try session.open(response: message, requestHash: requestHash, window: &request.window)
                authenticated = true
            } catch {
                return   // forged, corrupted or replayed: drop silently, like the reference client
            }
        }

        let incoming = Incoming(message: message, payload: payload, authenticated: authenticated)
        if let waiter = request.waiter {
            request.waiter = nil
            request.waiterToken = nil
            pending[address] = request
            waiter.resume(returning: incoming)
        } else {
            request.queue.append(incoming)
            pending[address] = request
        }
    }

    private func register(domain: Domain, uuid: Data, requestHash: Data?) -> Data {
        var address = Data.random(count: 16)
        while pending[address] != nil { address = Data.random(count: 16) }
        pending[address] = Pending(domain: domain, uuid: uuid, requestHash: requestHash, sentAt: Date())
        return address
    }

    private func nextResponse(_ address: Data, timeout: TimeInterval) async throws -> Incoming {
        guard var request = pending[address] else { throw LinkError.disconnected }
        if !request.queue.isEmpty {
            let first = request.queue.removeFirst()
            pending[address] = request
            return first
        }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Incoming, Error>) in
            let token = UUID()
            request.waiter = continuation
            request.waiterToken = token
            pending[address] = request
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(max(0, timeout) * 1_000_000_000))
                await self?.expireWaiter(address, token: token)
            }
        }
    }

    private func expireWaiter(_ address: Data, token: UUID) {
        guard var request = pending[address], request.waiterToken == token, let waiter = request.waiter else { return }
        request.waiter = nil
        request.waiterToken = nil
        pending[address] = request
        waiter.resume(throwing: LinkError.timedOut)
    }

    private func send(_ message: RoutableMessage) async throws {
        guard transport.isConnected else { throw LinkError.notConnected }
        startInboxIfNeeded()
        claimTransport()
        do {
            try await transport.send(message.encoded())
        } catch {
            throw LinkError.disconnected
        }
    }

    // MARK: Handshake

    /// Performs (or refreshes) the authenticated handshake with `domain`.
    func startSession(_ domain: Domain) async throws {
        let uuid = Data.random(count: 16)
        let address = register(domain: domain, uuid: uuid, requestHash: nil)
        defer { pending[address] = nil }
        let request = RoutableMessage(
            to: .domain(domain.rawValue),
            from: .routingAddress(address),
            payload: .sessionInfoRequest(publicKey: key.publicKeyX963, challenge: Data()),
            uuid: uuid)
        try await send(request)

        let deadline = Date().addingTimeInterval(Self.maxHandshakeLatency)
        while true {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { throw LinkError.timedOut }
            let reply = try await nextResponse(address, timeout: remaining)
            if let fault = reply.message.status?.faultRaw, fault != 0 {
                throw LinkError.protocolFault(MessageFault(rawValue: fault), raw: fault)
            }
            guard case .sessionInfo(let info)? = reply.message.payload else { continue }
            guard case .sessionInfoTag(let tag)? = reply.message.signatureData?.kind else {
                // Untagged session info is never trusted. A not-whitelisted key is the common case.
                if let parsed = try? SessionInfo(info), parsed.status == .keyNotOnWhitelist { throw LinkError.keyNotPaired }
                throw LinkError.handshakeFailed
            }
            let echoed = reply.message.requestUUID
            guard echoed.isEmpty || echoed == uuid else { throw LinkError.handshakeFailed }
            do {
                sessions[domain] = try DomainSession(domain: domain, vin: vin, key: key,
                                                     encodedSessionInfo: info, tag: tag,
                                                     challenge: echoed, receivedAt: Date())
                return
            } catch DomainSessionError.keyNotPaired {
                throw LinkError.keyNotPaired
            } catch {
                throw LinkError.handshakeFailed
            }
        }
    }

    // MARK: VCSEC

    /// Unauthenticated VCSEC status read (vehicle-command `BodyControllerState`, AuthMethodNone).
    /// Works while infotainment sleeps. Not cryptographically authenticated — display only.
    func vcsecStatus(timeout: TimeInterval = 4) async throws -> VCSEC.VehicleStatus {
        let uuid = Data.random(count: 16)
        let address = register(domain: .vehicleSecurity, uuid: uuid, requestHash: nil)
        defer { pending[address] = nil }
        try await send(RoutableMessage(
            to: .domain(Domain.vehicleSecurity.rawValue),
            from: .routingAddress(address),
            payload: .protobuf(VCSEC.getStatusRequest()),
            uuid: uuid,
            flags: RoutableMessage.flagEncryptResponse))
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { throw LinkError.timedOut }
            let reply = try await nextResponse(address, timeout: remaining)
            if let fault = reply.message.status?.faultRaw, fault != 0 {
                throw LinkError.protocolFault(MessageFault(rawValue: fault), raw: fault)
            }
            guard let payload = reply.payload,
                  let parsed = try? VCSEC.FromVCSEC(decoding: payload) else { continue }
            switch parsed {
            case .vehicleStatus(let status): return status
            case .commandStatus(let s) where s.operationStatus == 1: throw LinkError.busy
            case .nominalError(let e, let raw): throw LinkError.vehicleError(e, raw: raw)
            default: continue
            }
        }
    }

    /// Sends an authenticated VCSEC command (UnsignedMessage) and waits for its terminal reply.
    /// For RKE and closure commands a reply *without* commandStatus is terminal (vcsec.go).
    /// `OPERATIONSTATUS_WAIT` is reported as `.busy` and never retried here.
    func sendVCSECCommand(_ unsignedMessage: Data, timeout: TimeInterval) async throws -> VCSECReply {
        guard var session = sessions[.vehicleSecurity] else { throw LinkError.noSession(.vehicleSecurity) }
        let uuid = Data.random(count: 16)
        // Address is registered before sealing so the request hash can be attached afterwards.
        let address = register(domain: .vehicleSecurity, uuid: uuid, requestHash: nil)
        defer { pending[address] = nil }
        let sealed = try session.seal(unsignedMessage, routingAddress: address, uuid: uuid)
        sessions[.vehicleSecurity] = session
        pending[address] = Pending(domain: .vehicleSecurity, uuid: uuid, requestHash: sealed.requestHash, sentAt: Date())
        try await send(sealed.message)

        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { throw LinkError.timedOut }
            let reply = try await nextResponse(address, timeout: remaining)
            if let fault = reply.message.status?.faultRaw, fault != 0 {
                throw LinkError.protocolFault(MessageFault(rawValue: fault), raw: fault)
            }
            guard let payload = reply.payload else {
                // A reply with no payload decodes as an empty FromVCSECMessage: success.
                return VCSECReply(message: .empty, authenticated: reply.authenticated)
            }
            guard let parsed = try? VCSEC.FromVCSEC(decoding: payload) else { throw LinkError.malformedResponse }
            switch parsed {
            case .commandStatus(let status):
                if status.operationStatus == 1 { throw LinkError.busy }   // WAIT
                continue   // OK / ERROR are non-terminal: wait for the specific result
            case .nominalError(let e, let raw):
                throw LinkError.vehicleError(e, raw: raw)
            default:
                return VCSECReply(message: parsed, authenticated: reply.authenticated)
            }
        }
    }

    // MARK: Infotainment

    /// Sends an authenticated CarServer.Action and returns the *authenticated* response payload.
    /// Unencrypted infotainment replies are rejected because they feed safety decisions.
    func sendInfotainmentAction(_ action: Data, timeout: TimeInterval) async throws -> Data {
        guard var session = sessions[.infotainment] else { throw LinkError.noSession(.infotainment) }
        let uuid = Data.random(count: 16)
        let address = register(domain: .infotainment, uuid: uuid, requestHash: nil)
        defer { pending[address] = nil }
        let sealed = try session.seal(action, routingAddress: address, uuid: uuid)
        sessions[.infotainment] = session
        pending[address] = Pending(domain: .infotainment, uuid: uuid, requestHash: sealed.requestHash, sentAt: Date())
        try await send(sealed.message)

        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { throw LinkError.timedOut }
            let reply = try await nextResponse(address, timeout: remaining)
            if let fault = reply.message.status?.faultRaw, fault != 0 {
                throw LinkError.protocolFault(MessageFault(rawValue: fault), raw: fault)
            }
            guard reply.authenticated else { throw LinkError.unauthenticatedResponse }
            guard let payload = reply.payload else { throw LinkError.malformedResponse }
            return payload
        }
    }

    // MARK: Pairing

    /// Sends the add-key request exactly as vehicle-command does (raw ToVCSECMessage over BLE).
    /// The owner must then tap a key card on the console and confirm on the touchscreen.
    func sendAddKeyRequest(role: VCSEC.KeyRole) async throws {
        guard transport.isConnected else { throw LinkError.notConnected }
        let request = VCSEC.addKeyRequest(publicKey: key.publicKeyX963, role: role, formFactor: .iosDevice)
        do { try await transport.send(request) } catch { throw LinkError.disconnected }
    }
}
