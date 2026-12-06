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
}
