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

    func testRingTapThenHold() {
        var gate = R08Gate()
        XCTAssertFalse(gate.accept(4, at: 1))
        XCTAssertFalse(gate.accept(3, at: 2))
        XCTAssertTrue(gate.accept(4, at: 4.22))
        XCTAssertFalse(gate.accept(4, at: 5))
        XCTAssertFalse(gate.accept(3, at: 7))
        XCTAssertFalse(gate.accept(2, at: 8))
        XCTAssertFalse(gate.accept(4, at: 9))
        XCTAssertFalse(gate.accept(3, at: 12))
        XCTAssertFalse(gate.accept(4, at: 17))
    }

    func testActionMask() {
        let supported = R08Action.allCases.filter { $0.bit & 0xAF != 0 }
        XCTAssertEqual(supported, [.music, .video, .reading, .camera, .game])
        XCTAssertFalse(R08TouchConfig(mode: 255, minutes: 1).supported)
        XCTAssertFalse(R08TouchConfig(mode: 9, minutes: 0).supported)
    }
}
