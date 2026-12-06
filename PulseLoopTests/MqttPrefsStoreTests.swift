import XCTest
@testable import PulseLoop

private final class InMemoryMqttPasswordStore: MqttPasswordStoring, @unchecked Sendable {
    private var stored = ""
    deinit {}
    func read() -> String { stored }
    func save(_ password: String) { stored = password }
}

@MainActor
final class MqttPrefsStoreTests: XCTestCase {

    private func makeDefaults(name: String) -> UserDefaults {
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    func testDefaultsAndNormalization() {
        let prefs = MqttPrefs()
        XCTAssertFalse(prefs.enabled)
        XCTAssertFalse(prefs.isConfigured)
        XCTAssertEqual(prefs.normalizedDiscoveryPrefix, "homeassistant")
        XCTAssertEqual(prefs.normalizedBaseTopic, "pulseloop")
        XCTAssertEqual(prefs.normalizedWsPath, "/mqtt")
        XCTAssertEqual(prefs.effectiveSyncIntervalMinutes, 30)

        var custom = MqttPrefs(
            enabled: true,
            host: " mqtt.local ",
            port: 8084,
            useTls: true,
            transport: .websocket,
            wsPath: "ws/mqtt",
            discoveryPrefix: " /ha/ ",
            baseTopic: " /rings/ ",
            syncIntervalMinutes: 5
        )
        XCTAssertTrue(custom.isConfigured)
        XCTAssertEqual(custom.normalizedWsPath, "/ws/mqtt")
        XCTAssertEqual(custom.normalizedDiscoveryPrefix, "ha")
        XCTAssertEqual(custom.normalizedBaseTopic, "rings")
        XCTAssertEqual(custom.effectiveSyncIntervalMinutes, 15)

        custom.syncIntervalMinutes = 2000
        XCTAssertEqual(custom.effectiveSyncIntervalMinutes, 720)
    }

    func testRoundTripPersistenceAndMalformedFallback() {
        let suite = "MqttPrefsStoreTests.\(UUID().uuidString)"
        let defaults = makeDefaults(name: suite)
        let passwordStore = InMemoryMqttPasswordStore()
        let store = MqttPrefsStore(defaults: defaults, passwordStore: passwordStore)

        store.update {
            $0.enabled = true
            $0.host = "broker.example.com"
            $0.port = 8883
            $0.useTls = true
            $0.discoveredSensorKeys = ["battery", "heart_rate"]
        }
        store.setPassword("s3cr3t")

        let reloaded = MqttPrefsStore(defaults: defaults, passwordStore: passwordStore)
        XCTAssertTrue(reloaded.prefs.enabled)
        XCTAssertEqual(reloaded.prefs.host, "broker.example.com")
        XCTAssertEqual(reloaded.prefs.port, 8883)
        XCTAssertEqual(reloaded.prefs.discoveredSensorKeys, ["battery", "heart_rate"])
        XCTAssertTrue(reloaded.hasPassword())
        XCTAssertEqual(reloaded.getPassword(), "s3cr3t")

        // Malformed JSON falls back to defaults without crashing.
        defaults.set(Data("not json".utf8), forKey: MqttPrefsStore.prefsKey)
        let recovered = reloaded.reload()
        XCTAssertEqual(recovered, MqttPrefs())
    }
}
