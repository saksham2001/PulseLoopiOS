import Foundation
import Network

nonisolated struct MqttEndpointConfig: Equatable, Sendable {
    let host: String
    let port: Int
    let useTls: Bool
    let transport: MqttTransport
    let wsPath: String
    let username: String
    let password: String
    let clientId: String
}

nonisolated struct MqttMessage: Equatable, Sendable {
    let topic: String
    let payload: Data
    let qos: Int
    let retain: Bool

    init(topic: String, payload: Data, qos: Int = 1, retain: Bool = false) {
        self.topic = topic
        self.payload = payload
        self.qos = qos
        self.retain = retain
    }

    init(topic: String, payload: String, qos: Int = 1, retain: Bool = false) {
        self.topic = topic
        self.payload = Data(payload.utf8)
        self.qos = qos
        self.retain = retain
    }
}

nonisolated enum MqttClientError: LocalizedError {
    case invalidEndpoint(String)
    case connectionFailed(String)
    case timedOut(String)
    case connAckRejected(String)
    case pubAckMismatch(expected: Int, actual: Int)
    case connectionClosed

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint(let msg): return msg
        case .connectionFailed(let msg): return msg
        case .timedOut(let msg): return msg
        case .connAckRejected(let msg): return msg
        case .pubAckMismatch(let expected, let actual):
            return "Expected PUBACK packet id \(expected), got \(actual)"
        case .connectionClosed: return "MQTT connection closed by broker"
        }
    }
}

/// Async MQTT 3.1.1 connection backed by Apple's `Network.framework` (`NWConnection`), supporting
/// plain TCP, TLS (`mqtts://`), WebSocket (`ws://`), and WebSocket over TLS (`wss://`).
actor MqttConnection {
    private let config: MqttEndpointConfig
    private let timeoutSeconds: Double
    private var connection: NWConnection?
    private var receiveBuffer = Data()
    private var nextPacketId: Int = 1
    private var isConnected = false

    private let queue = DispatchQueue(label: "com.pulseloop.mqtt.connection")

    init(config: MqttEndpointConfig, timeoutSeconds: Double = 10) {
        self.config = config
        self.timeoutSeconds = timeoutSeconds
    }

    func connect() async throws {
        let conn = try makeConnection()
        connection = conn
        receiveBuffer.removeAll(keepingCapacity: false)

        try await startAndWaitReady(conn)

        let username = config.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let userArg: String? = username.isEmpty ? nil : username
        let passArg: String? = (userArg != nil && !config.password.isEmpty) ? config.password : nil

        let connectPacket = try MqttProtocol.encodeConnect(
            clientId: config.clientId,
            username: userArg,
            password: passArg,
            keepAliveSeconds: 60,
            cleanSession: true
        )
        try await send(connectPacket, on: conn)

        let packet = try await readNextPacket(on: conn)
        let connAck = try MqttProtocol.decodeConnAck(packet)
        guard connAck.returnCode == MqttProtocol.connAckAccepted else {
            throw MqttClientError.connAckRejected(MqttProtocol.connAckErrorDescription(connAck.returnCode))
        }
        isConnected = true
    }

    func publish(_ message: MqttMessage) async throws {
        guard let conn = connection, isConnected else {
            throw MqttClientError.connectionClosed
        }
        let packetId = nextPacketId
        if message.qos == 1 {
            nextPacketId = packetId >= 65_535 ? 1 : packetId + 1
        }
        let packet = try MqttProtocol.encodePublish(
            topic: message.topic,
            payload: message.payload,
            qos: message.qos,
            retain: message.retain,
            dup: false,
            packetId: packetId
        )
        try await send(packet, on: conn)

        if message.qos == 1 {
            while true {
                let reply = try await readNextPacket(on: conn)
                if reply.packetType == MqttProtocol.packetPingResp {
                    continue
                }
                let ackId = try MqttProtocol.decodePubAck(reply)
                guard ackId == packetId else {
                    throw MqttClientError.pubAckMismatch(expected: packetId, actual: ackId)
                }
                break
            }
        }
    }

    func ping() async throws {
        guard let conn = connection, isConnected else {
            throw MqttClientError.connectionClosed
        }
        try await send(MqttProtocol.encodePingReq(), on: conn)
        let reply = try await readNextPacket(on: conn)
        guard reply.packetType == MqttProtocol.packetPingResp else {
            throw MqttProtocol.MqttProtocolError.unexpectedPacketType(reply.packetType)
        }
    }

    func disconnect() async {
        let conn = connection
        isConnected = false
        connection = nil
        receiveBuffer.removeAll(keepingCapacity: false)
        guard let conn else { return }
        _ = try? await send(MqttProtocol.encodeDisconnect(), on: conn)
        conn.cancel()
    }

    func cancel() {
        isConnected = false
        connection?.cancel()
        connection = nil
        receiveBuffer.removeAll(keepingCapacity: false)
    }

    // MARK: - Network.framework transport

    private func makeConnection() throws -> NWConnection {
        let trimmedHost = config.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty, (1...65535).contains(config.port) else {
            throw MqttClientError.invalidEndpoint("Invalid broker host or port")
        }

        let tlsOptions: NWProtocolTLS.Options? = config.useTls ? NWProtocolTLS.Options() : nil
        let params = NWParameters(tls: tlsOptions, tcp: NWProtocolTCP.Options())

        switch config.transport {
        case .tcp:
            let host = NWEndpoint.Host(trimmedHost)
            guard let port = NWEndpoint.Port(rawValue: UInt16(config.port)) else {
                throw MqttClientError.invalidEndpoint("Invalid port: \(config.port)")
            }
            return NWConnection(host: host, port: port, using: params)

        case .websocket:
            let wsOptions = NWProtocolWebSocket.Options()
            wsOptions.autoReplyPing = true
            wsOptions.setAdditionalHeaders([("Sec-WebSocket-Protocol", "mqtt")])
            params.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)

            let url = try Self.buildWebSocketURL(
                host: trimmedHost,
                port: config.port,
                useTls: config.useTls,
                wsPath: config.wsPath
            )
            return NWConnection(to: .url(url), using: params)
        }
    }

    internal static func buildWebSocketURL(
        host: String,
        port: Int,
        useTls: Bool,
        wsPath: String
    ) throws -> URL {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let scheme = useTls ? "wss" : "ws"
        let escapedHost = trimmedHost.replacingOccurrences(of: "%", with: "%25")
        let hostForUrl = escapedHost.contains(":") && !escapedHost.hasPrefix("[")
            ? "[\(escapedHost)]"
            : escapedHost
        let path = MqttPrefs.normalizeWsPath(wsPath)
        guard let url = URL(string: "\(scheme)://\(hostForUrl):\(port)\(path)") else {
            throw MqttClientError.invalidEndpoint("Invalid WebSocket URL")
        }
        return url
    }

    private func startAndWaitReady(_ conn: NWConnection) async throws {
        try await withTimeout(seconds: timeoutSeconds, label: "MQTT connect timed out") {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    var resumed = false
                    let lock = NSLock()
                    @Sendable func finish(_ result: Result<Void, Error>) {
                        lock.lock()
                        defer { lock.unlock() }
                        guard !resumed else { return }
                        resumed = true
                        conn.stateUpdateHandler = nil
                        cont.resume(with: result)
                    }

                    conn.stateUpdateHandler = { state in
                        switch state {
                        case .ready:
                            finish(.success(()))
                        case .failed(let error):
                            finish(.failure(MqttClientError.connectionFailed(error.localizedDescription)))
                        case .cancelled:
                            finish(.failure(MqttClientError.connectionClosed))
                        case .waiting(let error):
                            // Surface immediate DNS/refused errors instead of hanging for the full timeout.
                            if case .posix(let code) = error, code == .ECONNREFUSED {
                                finish(.failure(MqttClientError.connectionFailed(error.localizedDescription)))
                            }
                        default:
                            break
                        }
                    }
                    conn.start(queue: self.queue)
                }
            } onCancel: {
                conn.cancel()
            }
        }
    }

    private func send(_ data: Data, on conn: NWConnection) async throws {
        let context: NWConnection.ContentContext
        if config.transport == .websocket {
            let meta = NWProtocolWebSocket.Metadata(opcode: .binary)
            context = NWConnection.ContentContext(identifier: "mqtt", metadata: [meta])
        } else {
            context = .defaultMessage
        }

        try await withTimeout(seconds: timeoutSeconds, label: "MQTT write timed out") {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    conn.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { error in
                        if let error {
                            cont.resume(throwing: MqttClientError.connectionFailed(error.localizedDescription))
                        } else {
                            cont.resume()
                        }
                    })
                }
            } onCancel: {
                conn.cancel()
            }
        }
    }

    private func readNextPacket(on conn: NWConnection) async throws -> MqttProtocol.MqttPacket {
        if let existing = try MqttProtocol.parsePacket(from: &receiveBuffer) {
            return existing
        }
        return try await withTimeout(seconds: timeoutSeconds, label: "MQTT read timed out") {
            while true {
                try Task.checkCancellation()
                let chunk = try await self.receiveChunk(on: conn)
                if let packet = try await self.appendAndParsePacket(chunk) {
                    return packet
                }
            }
        }
    }

    private func appendAndParsePacket(_ chunk: Data) throws -> MqttProtocol.MqttPacket? {
        receiveBuffer.append(chunk)
        return try MqttProtocol.parsePacket(from: &receiveBuffer)
    }

    private func receiveChunk(on conn: NWConnection) async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
                func issueReceive() {
                    conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                        if let error {
                            cont.resume(throwing: MqttClientError.connectionFailed(error.localizedDescription))
                            return
                        }
                        if let data, !data.isEmpty {
                            cont.resume(returning: data)
                            return
                        }
                        if isComplete {
                            cont.resume(throwing: MqttClientError.connectionClosed)
                            return
                        }
                        // WebSocket control/empty frames can deliver empty data without completion.
                        issueReceive()
                    }
                }
                issueReceive()
            }
        } onCancel: {
            conn.cancel()
        }
    }

    private func withTimeout<T: Sendable>(
        seconds: Double,
        label: String,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw MqttClientError.timedOut(label)
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }
}

/// Reusable MQTT session pool for low-latency live streaming (~5 s cadence).
actor MqttSessionPool {
    static let shared = MqttSessionPool()

    private var activeConfig: MqttEndpointConfig?
    private var connection: MqttConnection?
    private var isBusy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func publish(config: MqttEndpointConfig, messages: [MqttMessage]) async throws {
        await acquireLock()
        defer { releaseLock() }

        if activeConfig != config {
            await closeLocked()
        }

        let wasReused = connection != nil
        do {
            try await publishOnce(config: config, messages: messages)
        } catch {
            await closeLocked()
            // If a pooled connection went stale, perform one transparent reconnect-and-retry.
            if wasReused, !(error is CancellationError) {
                do {
                    try await publishOnce(config: config, messages: messages)
                    return
                } catch {
                    await closeLocked()
                    throw error
                }
            }
            throw error
        }
    }

    func close() async {
        await acquireLock()
        defer { releaseLock() }
        await closeLocked()
    }

    private func publishOnce(config: MqttEndpointConfig, messages: [MqttMessage]) async throws {
        if connection == nil {
            let conn = MqttConnection(config: config)
            do {
                try await conn.connect()
            } catch {
                await conn.cancel()
                throw error
            }
            activeConfig = config
            connection = conn
        }
        guard let conn = connection else { throw MqttClientError.connectionClosed }
        for msg in messages {
            try await conn.publish(msg)
        }
    }

    private func closeLocked() async {
        let conn = connection
        connection = nil
        activeConfig = nil
        await conn?.disconnect()
    }

    private func acquireLock() async {
        if !isBusy {
            isBusy = true
            return
        }
        await withCheckedContinuation { cont in
            waiters.append(cont)
        }
    }

    private func releaseLock() {
        if waiters.isEmpty {
            isBusy = false
        } else {
            let next = waiters.removeFirst()
            next.resume()
        }
    }
}

nonisolated enum MqttClient {
    static func testConnection(config: MqttEndpointConfig) async throws {
        let conn = MqttConnection(config: config)
        do {
            try await conn.connect()
            try await conn.ping()
            await conn.disconnect()
        } catch {
            await conn.cancel()
            throw error
        }
    }

    static func publishAll(config: MqttEndpointConfig, messages: [MqttMessage]) async throws {
        let conn = MqttConnection(config: config)
        do {
            try await conn.connect()
            for message in messages {
                try await conn.publish(message)
            }
            await conn.disconnect()
        } catch {
            await conn.cancel()
            throw error
        }
    }
}
