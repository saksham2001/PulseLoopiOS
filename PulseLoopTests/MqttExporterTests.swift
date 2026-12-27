import XCTest
import SwiftData
@testable import PulseLoop

private final class StubMqttPasswordStore: MqttPasswordStoring, @unchecked Sendable {
    var password = ""
    deinit {}
    func read() -> String { password }
    func save(_ password: String) { self.password = password }
}

@MainActor
final class MqttExporterTests: XCTestCase {

    func testBuildWebSocketUrlHandlesPlainTlsAndIpv6Zone() throws {
        let ws = try MqttConnection.buildWebSocketURL(host: "broker.local", port: 8083, useTls: false, wsPath: "mqtt")
        XCTAssertEqual(ws.absoluteString, "ws://broker.local:8083/mqtt")

        let wss = try MqttConnection.buildWebSocketURL(host: "broker.example.com", port: 8084, useTls: true, wsPath: "/ws")
        XCTAssertEqual(wss.absoluteString, "wss://broker.example.com:8084/ws")

        let ipv6 = try MqttConnection.buildWebSocketURL(host: "fe80::1%en0", port: 8083, useTls: false, wsPath: "/mqtt")
        XCTAssertEqual(ipv6.absoluteString, "ws://[fe80::1%25en0]:8083/mqtt")
    }

    func testRealDeviceFiltersDemoRingAndCollectSnapshotExcludesMockMeasurements() throws {
        let context = try TestSupport.makeContext()

        let demoDevice = Device(name: "Demo Ring", advertisedName: "Demo Ring", deviceType: .colmiR02)
        context.insert(demoDevice)
        try context.save()
        XCTAssertNil(MqttExporter.realDevice(context: context))

        context.delete(demoDevice)
        let realDevice = Device(
            name: "R02_ABCD",
            batteryPercent: 88,
            deviceType: .colmiR02,
            capabilities: [.battery, .heartRate, .stress]
        )
        realDevice.lastSyncAt = Date(timeIntervalSince1970: 1_700_000_000)
        context.insert(realDevice)

        context.insert(Measurement(
            kind: .heartRate,
            value: 199,
            unit: "bpm",
            timestamp: Date(timeIntervalSince1970: 1_700_000_200),
            source: .mock
        ))
        context.insert(Measurement(
            kind: .heartRate,
            value: 64,
            unit: "bpm",
            timestamp: Date(timeIntervalSince1970: 1_700_000_100),
            source: .history
        ))
        try context.save()

        let fetchedDevice = try XCTUnwrap(MqttExporter.realDevice(context: context))
        let snapshot = MqttExporter.collectSnapshot(context: context, device: fetchedDevice, liveWorkout: nil)
        XCTAssertEqual(snapshot.batteryPercent, 88)
        XCTAssertEqual(snapshot.heartRateBpm, 64)
        XCTAssertTrue(snapshot.availableKinds.contains(MeasurementKind.heartRate.rawValue))
        XCTAssertFalse(snapshot.availableKinds.contains(MeasurementKind.stress.rawValue))
        XCTAssertNotNil(snapshot.lastSyncIso)

        let suite = "MqttExporterTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MqttPrefsStore(defaults: defaults, passwordStore: StubMqttPasswordStore())
        let config = MqttExporter.buildEndpointConfig(
            prefs: MqttPrefs(enabled: true, host: "broker.local"),
            store: store,
            deviceId: UUID().uuidString
        )
        XCTAssertTrue(config.clientId.hasPrefix("pl_"))
        XCTAssertLessThanOrEqual(config.clientId.count, 23)
    }

    // MARK: - Latest vitals

    private static let base = Date(timeIntervalSince1970: 1_700_000_000)

    /// Autosave off, so a test's unsaved edits stay unsaved until it reads them.
    private func makeRingContext() throws -> (context: ModelContext, ring: Device) {
        let context = try TestSupport.makeContext()
        context.autosaveEnabled = false
        let ring = Device(name: "R02_ABCD", deviceType: .colmiR02, capabilities: [.heartRate, .spo2, .stress, .hrv])
        context.insert(ring)
        return (context, ring)
    }

    @discardableResult
    private func insert(
        _ kind: MeasurementKind,
        _ value: Double,
        at offset: Double,
        source: MeasurementSource = .history,
        into context: ModelContext
    ) -> PulseLoop.Measurement {
        let row = PulseLoop.Measurement(
            kind: kind, value: value, unit: kind.unit, timestamp: Self.base.addingTimeInterval(offset), source: source
        )
        context.insert(row)
        return row
    }

    func testLatestVitalIsFoundUnderManyNewerDemoRows() throws {
        let (context, ring) = try makeRingContext()
        insert(.heartRate, 61, at: 0, into: context)
        insert(.heartRate, 64, at: 10, into: context)
        for index in 0..<300 {
            let row = insert(.heartRate, 199, at: Double(100 + index), source: .mock, into: context)
            if index % 2 == 0 { row.sourceRaw = "demo" }
        }
        try context.save()

        let snapshot = MqttExporter.collectSnapshot(context: context, device: ring, liveWorkout: nil)
        XCTAssertEqual(snapshot.heartRateBpm, 64)
        XCTAssertEqual(snapshot.availableKinds, [MeasurementKind.heartRate.rawValue])
    }

    func testKindsWithOnlyDemoRowsOrNoRowsAreAbsent() throws {
        let (context, ring) = try makeRingContext()
        XCTAssertEqual(MqttExporter.collectSnapshot(context: context, device: ring, liveWorkout: nil).availableKinds, [])

        insert(.stress, 40, at: 0, source: .mock, into: context)
        insert(.hrv, 55, at: 0, into: context).sourceRaw = "demo"
        insert(.spo2, 97, at: 0, into: context)
        try context.save()

        let snapshot = MqttExporter.collectSnapshot(context: context, device: ring, liveWorkout: nil)
        XCTAssertNil(snapshot.stressScore)
        XCTAssertNil(snapshot.hrvMs)
        XCTAssertNil(snapshot.heartRateBpm)
        XCTAssertEqual(snapshot.spo2Percent, 97)
        XCTAssertEqual(snapshot.availableKinds, [MeasurementKind.spo2.rawValue])
    }

    func testNewestTimestampWinsRegardlessOfInsertOrder() throws {
        let (context, ring) = try makeRingContext()
        for (value, offset) in [(70.0, 20.0), (72.0, 40.0), (71.0, 30.0), (60.0, 0.0)] {
            insert(.heartRate, value, at: offset, into: context)
            try context.save()
        }
        XCTAssertEqual(MqttExporter.collectSnapshot(context: context, device: ring, liveWorkout: nil).heartRateBpm, 72)
    }

    /// The publisher reads the app's shared context, which can hold edits that are not saved yet.
    func testLatestVitalSeesUnsavedEdits() throws {
        let (context, ring) = try makeRingContext()
        let rows = (0..<6).map { insert(.heartRate, Double(60 + $0), at: Double($0), into: context) }
        try context.save()
        func heartRate() -> Int? {
            MqttExporter.collectSnapshot(context: context, device: ring, liveWorkout: nil).heartRateBpm
        }
        XCTAssertEqual(heartRate(), 65)

        context.delete(rows[5])
        XCTAssertEqual(heartRate(), 64, "unsaved delete of the newest row")
        rows[4].sourceRaw = MeasurementSource.mock.rawValue
        XCTAssertEqual(heartRate(), 63, "newest row turned demo, unsaved")
        rows[3].timestamp = Self.base.addingTimeInterval(-100)
        XCTAssertEqual(heartRate(), 62, "newest row moved back, unsaved")
        rows[2].value = 90
        XCTAssertEqual(heartRate(), 90, "newest row revised, unsaved")
        rows[0].timestamp = Self.base.addingTimeInterval(500)
        XCTAssertEqual(heartRate(), 60, "oldest row moved to the top, unsaved")
        insert(.heartRate, 77, at: 900, into: context)
        XCTAssertEqual(heartRate(), 77, "unsaved insert")
        insert(.heartRate, 199, at: 901, source: .mock, into: context)
        XCTAssertEqual(heartRate(), 77, "unsaved demo insert")
    }
}
