import Foundation

/// Pure-Swift implementation of the MQTT 3.1.1 wire protocol subset used by PulseLoop.
///
/// Supports encoding/decoding of CONNECT, CONNACK, PUBLISH, PUBACK, PINGREQ, PINGRESP,
/// and DISCONNECT packets. No UI or Network dependencies so it can be unit-tested directly.
nonisolated enum MqttProtocol {
    static let packetConnect = 1
    static let packetConnAck = 2
    static let packetPublish = 3
    static let packetPubAck = 4
    static let packetPingReq = 12
    static let packetPingResp = 13
    static let packetDisconnect = 14

    static let connAckAccepted = 0
    static let maxRemainingLength = 268_435_455 // 0xFF, 0xFF, 0xFF, 0x7F
    static let maxStringLength = 65_535

    struct MqttPacket: Equatable, Sendable {
        let packetType: Int
        let flags: Int
        let body: Data
    }

    struct MqttConnAck: Equatable, Sendable {
        let sessionPresent: Bool
        let returnCode: Int
    }

    enum MqttProtocolError: Error, Equatable, LocalizedError {
        case invalidArgument(String)
        case malformedRemainingLength
        case incompletePacket
        case unexpectedPacketType(Int)
        case malformedPacket(String)

        var errorDescription: String? {
            switch self {
            case .invalidArgument(let msg): return msg
            case .malformedRemainingLength: return "Malformed MQTT remaining length"
            case .incompletePacket: return "Incomplete MQTT packet"
            case .unexpectedPacketType(let t): return "Unexpected MQTT packet type: \(t)"
            case .malformedPacket(let msg): return "Malformed MQTT packet: \(msg)"
            }
        }
    }

    // MARK: - Remaining length (MQTT 3.1.1 §2.2.3)

    static func encodeRemainingLength(_ length: Int) throws -> Data {
        guard length >= 0 && length <= maxRemainingLength else {
            throw MqttProtocolError.invalidArgument(
                "Remaining length out of range: \(length) (must be 0...\(maxRemainingLength))"
            )
        }
        var out = Data()
        var value = length
        repeat {
            var byte = UInt8(value % 128)
            value /= 128
            if value > 0 {
                byte |= 0x80
            }
            out.append(byte)
        } while value > 0
        return out
    }

    /// Returns `(length, bytesConsumed)` if enough bytes exist at `offset`, or `nil` when more
    /// bytes are needed. Throws `malformedRemainingLength` if the 4th byte has its continuation bit set.
    static func decodeRemainingLength(from data: Data, offset: Int = 0) throws -> (length: Int, bytesConsumed: Int)? {
        var multiplier = 1
        var value = 0
        var index = data.startIndex.advanced(by: offset)
        var consumed = 0

        while index < data.endIndex {
            let byte = Int(data[index])
            consumed += 1
            value += (byte & 0x7F) * multiplier
            if (byte & 0x80) != 0 {
                if consumed >= 4 {
                    throw MqttProtocolError.malformedRemainingLength
                }
                multiplier *= 128
                index = data.index(after: index)
            } else {
                return (value, consumed)
            }
        }
        return nil
    }

    // MARK: - UTF-8 string helper

    static func appendMqttString(_ value: String, to out: inout Data) throws {
        let bytes = Data(value.utf8)
        guard bytes.count <= maxStringLength else {
            throw MqttProtocolError.invalidArgument("MQTT string exceeds 65535 bytes: \(bytes.count)")
        }
        out.append(UInt8((bytes.count >> 8) & 0xFF))
        out.append(UInt8(bytes.count & 0xFF))
        out.append(bytes)
    }

    // MARK: - Packet encoders

    static func encodeConnect(
        clientId: String,
        username: String? = nil,
        password: String? = nil,
        keepAliveSeconds: Int = 60,
        cleanSession: Bool = true
    ) throws -> Data {
        if password != nil && username == nil {
            throw MqttProtocolError.invalidArgument("Password provided without a username")
        }
        let clientIdBytes = Data(clientId.utf8)
        guard clientIdBytes.count <= maxStringLength else {
            throw MqttProtocolError.invalidArgument("Client id UTF-8 length exceeds 65535 bytes: \(clientIdBytes.count)")
        }

        var body = Data()
        try appendMqttString("MQTT", to: &body)
        body.append(0x04) // protocol level 3.1.1

        var connectFlags: UInt8 = 0
        if cleanSession { connectFlags |= 0x02 }
        if username != nil { connectFlags |= 0x80 }
        if password != nil { connectFlags |= 0x40 }
        body.append(connectFlags)

        let keepAlive = UInt16(keepAliveSeconds & 0xFFFF)
        body.append(UInt8((keepAlive >> 8) & 0xFF))
        body.append(UInt8(keepAlive & 0xFF))

        try appendMqttString(clientId, to: &body)
        if let username { try appendMqttString(username, to: &body) }
        if let password { try appendMqttString(password, to: &body) }

        var packet = Data([0x10])
        try packet.append(encodeRemainingLength(body.count))
        packet.append(body)
        return packet
    }

    static func encodePublish(
        topic: String,
        payload: Data,
        qos: Int = 1,
        retain: Bool = false,
        dup: Bool = false,
        packetId: Int = 1
    ) throws -> Data {
        guard !topic.isEmpty else {
            throw MqttProtocolError.invalidArgument("Topic must not be empty")
        }
        guard qos == 0 || qos == 1 else {
            throw MqttProtocolError.invalidArgument("QoS must be 0 or 1, got: \(qos)")
        }
        if qos == 1 {
            guard (1...65_535).contains(packetId) else {
                throw MqttProtocolError.invalidArgument("Packet id must be in 1...65535 for QoS 1, got: \(packetId)")
            }
        }

        var body = Data()
        try appendMqttString(topic, to: &body)
        if qos == 1 {
            body.append(UInt8((packetId >> 8) & 0xFF))
            body.append(UInt8(packetId & 0xFF))
        }
        body.append(payload)

        var fixedHeader: UInt8 = 0x30
        if dup && qos > 0 { fixedHeader |= 0x08 }
        fixedHeader |= UInt8((qos & 0x03) << 1)
        if retain { fixedHeader |= 0x01 }

        var packet = Data([fixedHeader])
        try packet.append(encodeRemainingLength(body.count))
        packet.append(body)
        return packet
    }

    static func encodePubAck(packetId: Int) throws -> Data {
        guard (1...65_535).contains(packetId) else {
            throw MqttProtocolError.invalidArgument("Packet id must be in 1...65535, got: \(packetId)")
        }
        return Data([
            0x40,
            0x02,
            UInt8((packetId >> 8) & 0xFF),
            UInt8(packetId & 0xFF),
        ])
    }

    static func encodePingReq() -> Data {
        Data([0xC0, 0x00])
    }

    static func encodeDisconnect() -> Data {
        Data([0xE0, 0x00])
    }

    // MARK: - Packet parsing & decoding

    /// Non-destructively checks `buffer` for a complete MQTT packet. Returns `nil` when more bytes
    /// are needed; consumes and returns the packet when complete.
    static func parsePacket(from buffer: inout Data) throws -> MqttPacket? {
        guard buffer.count >= 2 else { return nil }
        let headerByte = Int(buffer[buffer.startIndex])
        let packetType = (headerByte >> 4) & 0x0F
        let flags = headerByte & 0x0F

        guard let (remainingLength, lengthBytes) = try decodeRemainingLength(from: buffer, offset: 1) else {
            return nil
        }

        let totalLength = 1 + lengthBytes + remainingLength
        guard buffer.count >= totalLength else { return nil }

        let bodyStart = buffer.startIndex.advanced(by: 1 + lengthBytes)
        let bodyEnd = buffer.startIndex.advanced(by: totalLength)
        let body = Data(buffer[bodyStart..<bodyEnd])
        buffer.removeFirst(totalLength)
        return MqttPacket(packetType: packetType, flags: flags, body: body)
    }

    static func decodeConnAck(_ packet: MqttPacket) throws -> MqttConnAck {
        guard packet.packetType == packetConnAck else {
            throw MqttProtocolError.unexpectedPacketType(packet.packetType)
        }
        guard packet.body.count == 2 else {
            throw MqttProtocolError.malformedPacket("CONNACK body length must be 2, got \(packet.body.count)")
        }
        let sessionPresent = (packet.body[packet.body.startIndex] & 0x01) != 0
        let returnCode = Int(packet.body[packet.body.index(after: packet.body.startIndex)])
        return MqttConnAck(sessionPresent: sessionPresent, returnCode: returnCode)
    }

    static func decodePubAck(_ packet: MqttPacket) throws -> Int {
        guard packet.packetType == packetPubAck else {
            throw MqttProtocolError.unexpectedPacketType(packet.packetType)
        }
        guard packet.body.count == 2 else {
            throw MqttProtocolError.malformedPacket("PUBACK body length must be 2, got \(packet.body.count)")
        }
        let high = Int(packet.body[packet.body.startIndex])
        let low = Int(packet.body[packet.body.index(after: packet.body.startIndex)])
        return (high << 8) | low
    }

    static func connAckErrorDescription(_ returnCode: Int) -> String {
        switch returnCode {
        case 0: return "Connection accepted"
        case 1: return "Unacceptable protocol version (code 1)"
        case 2: return "Identifier rejected (code 2)"
        case 3: return "Server unavailable (code 3)"
        case 4: return "Bad username or password (code 4)"
        case 5: return "Not authorized (code 5)"
        default: return "Broker rejected connection (code \(returnCode))"
        }
    }
}
