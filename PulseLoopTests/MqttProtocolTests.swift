import XCTest
@testable import PulseLoop

final class MqttProtocolTests: XCTestCase {

    func testRemainingLengthEncodeDecodeBoundaryValues() throws {
        let cases: [(Int, [UInt8])] = [
            (0, [0x00]),
            (127, [0x7F]),
            (128, [0x80, 0x01]),
            (16_383, [0xFF, 0x7F]),
            (16_384, [0x80, 0x80, 0x01]),
            (2_097_151, [0xFF, 0xFF, 0x7F]),
            (2_097_152, [0x80, 0x80, 0x80, 0x01]),
            (268_435_455, [0xFF, 0xFF, 0xFF, 0x7F]),
        ]

        for (value, expected) in cases {
            let encoded = try MqttProtocol.encodeRemainingLength(value)
            XCTAssertEqual([UInt8](encoded), expected, "encode(\(value))")
            let decoded = try MqttProtocol.decodeRemainingLength(from: encoded)
            XCTAssertEqual(decoded?.length, value, "decode(\(value))")
            XCTAssertEqual(decoded?.bytesConsumed, expected.count)
        }
    }

    func testMalformedRemainingLengthThrows() {
        let malformed = Data([0x80, 0x80, 0x80, 0x80])
        XCTAssertThrowsError(try MqttProtocol.decodeRemainingLength(from: malformed)) { err in
            XCTAssertEqual(err as? MqttProtocol.MqttProtocolError, .malformedRemainingLength)
        }
    }

    func testEncodeConnectWithAndWithoutAuth() throws {
        let bare = try MqttProtocol.encodeConnect(clientId: "pl_1234", keepAliveSeconds: 60)
        XCTAssertEqual(bare[0], 0x10)

        let authed = try MqttProtocol.encodeConnect(
            clientId: "pl_1234",
            username: "alice",
            password: "secret",
            keepAliveSeconds: 60,
            cleanSession: true
        )
        XCTAssertEqual(authed[0], 0x10)
        // Connect flags byte at index 9: cleanSession (0x02) | user (0x80) | pass (0x40) = 0xC2
        XCTAssertEqual(authed[9], 0xC2)
    }

    func testEncodeConnectRejectsPasswordWithoutUsername() {
        XCTAssertThrowsError(try MqttProtocol.encodeConnect(clientId: "pl_1", username: nil, password: "secret"))
    }

    func testEncodeAndParsePublishQos0AndQos1AndTombstone() throws {
        let qos1 = try MqttProtocol.encodePublish(
            topic: "pulseloop/ring/state",
            payload: Data("{\"steps\":100}".utf8),
            qos: 1,
            retain: true,
            dup: false,
            packetId: 42
        )
        var buffer = qos1
        let parsed = try MqttProtocol.parsePacket(from: &buffer)
        XCTAssertEqual(parsed?.packetType, MqttProtocol.packetPublish)
        XCTAssertEqual(parsed?.flags, 0x03) // QoS 1 + retain
        XCTAssertTrue(buffer.isEmpty)

        let tombstone = try MqttProtocol.encodePublish(
            topic: "homeassistant/sensor/id/steps/config",
            payload: Data(),
            qos: 1,
            retain: true,
            packetId: 43
        )
        var tombBuf = tombstone
        let parsedTomb = try MqttProtocol.parsePacket(from: &tombBuf)
        XCTAssertNotNil(parsedTomb)
        XCTAssertTrue(tombBuf.isEmpty)
    }

    func testFragmentedAndBatchedParsing() throws {
        let ping = MqttProtocol.encodePingReq()
        let disc = MqttProtocol.encodeDisconnect()
        var stream = Data()

        // Feed 1 byte at a time
        stream.append(ping[0])
        XCTAssertNil(try MqttProtocol.parsePacket(from: &stream))
        stream.append(ping[1])
        stream.append(disc)

        let first = try MqttProtocol.parsePacket(from: &stream)
        let second = try MqttProtocol.parsePacket(from: &stream)
        XCTAssertEqual(first?.packetType, MqttProtocol.packetPingReq)
        XCTAssertEqual(second?.packetType, MqttProtocol.packetDisconnect)
        XCTAssertTrue(stream.isEmpty)
    }

    func testDecodeConnAckAndPubAck() throws {
        let connAckPacket = MqttProtocol.MqttPacket(
            packetType: MqttProtocol.packetConnAck,
            flags: 0,
            body: Data([0x01, 0x00])
        )
        let ack = try MqttProtocol.decodeConnAck(connAckPacket)
        XCTAssertTrue(ack.sessionPresent)
        XCTAssertEqual(ack.returnCode, MqttProtocol.connAckAccepted)

        let pubAckData = try MqttProtocol.encodePubAck(packetId: 513)
        var buf = pubAckData
        let pubAckPacket = try XCTUnwrap(try MqttProtocol.parsePacket(from: &buf))
        XCTAssertEqual(try MqttProtocol.decodePubAck(pubAckPacket), 513)
    }
}
