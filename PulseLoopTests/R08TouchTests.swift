import XCTest
@testable import PulseLoop

final class R08TouchTests: XCTestCase {
    func testReadsSettingsAndIgnoresWriteAcknowledgements() {
        let baseline = ColmiPacket.frame([0x3B, 1, 0, 0, 1])
        XCTAssertEqual(R08TouchConfig.decode(baseline), .original)
        XCTAssertEqual(R08TouchConfig.decode(ColmiPacket.frame([0x3B, 1, 0, 1, 1])), .music)
        XCTAssertNil(R08TouchConfig.decode(ColmiPacket.frame([0x3B, 2, 0, 1, 1])))
        XCTAssertNil(R08TouchConfig.decode(ColmiPacket.frame([0x3B, 1, 1, 1, 1])))
        var bad = baseline
        bad[4] = 9
        XCTAssertNil(R08TouchConfig.decode(bad))
        XCTAssertNil(R08TouchConfig.decode(Data([0x3B, 1, 0])))
    }

    func testCommandsPreserveOneMinuteTimeout() {
        XCTAssertEqual(R08TouchConfig.original.command, Data([0x3B, 2, 0, 0, 1]))
        XCTAssertEqual(R08TouchConfig.music.command, Data([0x3B, 2, 0, 1, 1]))
        XCTAssertEqual(R08TouchConfig.read, Data([0x3B, 1, 0]))
    }

    func testActivationRequiresFreshArmAndCanOnlyFireOnce() {
        var gate = R08Gate()
        XCTAssertFalse(gate.consume(at: 2))
        gate.arm(at: 3)
        XCTAssertFalse(gate.consume(at: 3.1))
        gate.arm(at: 4)
        XCTAssertFalse(gate.consume(at: 10))
        gate.arm(at: 12)
        XCTAssertTrue(gate.consume(at: 13.5))
        XCTAssertFalse(gate.consume(at: 13.6))
    }
}
