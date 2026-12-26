import XCTest
@testable import PulseLoop

final class DeviceHeroStatusTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    func testConnectedWithBatteryShowsChipAndDisconnect() {
        let s = DeviceHeroStatus.make(state: .connected, connectedName: "Jring 56ff",
            knownName: "Jring 56ff", batteryPercent: 82, lastSync: nil, now: now)
        XCTAssertEqual(s.title, "Jring 56ff")
        XCTAssertEqual(s.statusLine, expectedLabel("Connected", "已连接"))
        XCTAssertEqual(s.batteryText, "82%")
        XCTAssertEqual(s.action, .disconnect)
        XCTAssertEqual(s.actionTitle, expectedLabel("Disconnect", "断开连接"))
    }

    func testConnectedWithNilBatteryHidesChip() {
        let s = DeviceHeroStatus.make(state: .connected, connectedName: "Colmi R11",
            knownName: "Colmi R11", batteryPercent: nil, lastSync: nil, now: now)
        XCTAssertNil(s.batteryText)
    }

    func testKnownButDisconnectedShowsConnect() {
        let s = DeviceHeroStatus.make(state: .disconnected, connectedName: nil,
            knownName: "Jring 56ff", batteryPercent: nil, lastSync: nil, now: now)
        XCTAssertEqual(s.title, "Jring 56ff")
        XCTAssertEqual(s.statusLine, expectedLabel("Disconnected", "未连接"))
        XCTAssertEqual(s.action, .connect)
    }

    func testNoDeviceShowsSetUp() {
        let s = DeviceHeroStatus.make(state: .idle, connectedName: nil,
            knownName: nil, batteryPercent: nil, lastSync: nil, now: now)
        XCTAssertEqual(s.title, expectedLabel("No ring connected", "未连接戒指"))
        XCTAssertEqual(s.statusLine, expectedLabel("No ring paired", "未配对戒指"))
        XCTAssertEqual(s.action, .setUp)
    }

    func testSyncTextNilWhenNoSamples() {
        let s = DeviceHeroStatus.make(state: .connected, connectedName: "Jring 56ff",
            knownName: "Jring 56ff", batteryPercent: 50, lastSync: nil, now: now)
        XCTAssertNil(s.syncText)
    }

    func testSyncTextPresentWithLastSync() {
        let s = DeviceHeroStatus.make(state: .connected, connectedName: "Jring 56ff",
            knownName: "Jring 56ff", batteryPercent: 50,
            lastSync: now.addingTimeInterval(-120), now: now)
        XCTAssertEqual(s.syncText?.hasPrefix(expectedLabel("Synced", "同步于")) == true, true)
    }

    /// Support level defaults to `.full` (so the badge never shows for a shipped ring) and is carried
    /// through `make` when the caller knows the family is experimental.
    func testSupportLevelDefaultsToFullAndPropagates() {
        let full = DeviceHeroStatus.make(state: .connected, connectedName: "Colmi R11",
            knownName: "Colmi R11", batteryPercent: 50, lastSync: nil, now: now)
        XCTAssertEqual(full.supportLevel, .full)
        XCTAssertNil(full.supportLevel.badgeLabel)

        let limited = DeviceHeroStatus.make(state: .connected, connectedName: "TK5",
            knownName: "TK5", batteryPercent: 50, lastSync: nil, now: now, supportLevel: .limited)
        XCTAssertEqual(limited.supportLevel, .limited)
        XCTAssertEqual(limited.supportLevel.badgeLabel, expectedLabel("Limited support", "部分支持"))
    }
}
