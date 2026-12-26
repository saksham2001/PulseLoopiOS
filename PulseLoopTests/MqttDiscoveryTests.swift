import XCTest
@testable import PulseLoop

final class MqttDiscoveryTests: XCTestCase {

    private func makeDevice(
        name: String = "R02_1234",
        modelDisplayName: String? = "Colmi R02",
        deviceType: RingDeviceType = .colmiR02,
        capabilities: Set<WearableCapability> = [.battery, .heartRate, .spo2, .hrv, .stress, .temperature, .steps, .sleep, .remSleep],
        peripheralIdentifier: String? = "AA:BB:CC:DD:12:34",
        firmware: String? = "3.00.08"
    ) -> MqttDeviceInfo {
        MqttDeviceInfo(
            id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
            name: name,
            advertisedName: name,
            peripheralIdentifier: peripheralIdentifier,
            bleAddressHint: nil,
            firmwareVersion: firmware,
            wearableModelID: "colmi-r02",
            modelDisplayName: modelDisplayName,
            deviceType: deviceType,
            capabilities: capabilities,
            lastSyncAt: Date(timeIntervalSince1970: 1_700_000_000),
            lastFullSyncAt: nil
        )
    }

    func testSanitizeSlugAndIdentity() {
        XCTAssertEqual(MqttDiscovery.sanitizeSlug("My Colmi R02!!"), "my_colmi_r02")
        XCTAssertEqual(MqttDiscovery.sanitizeSlug("___"), "ring")

        let device = makeDevice()
        let identity = MqttDiscovery.resolveDeviceIdentity(device: device, prefs: MqttPrefs())
        XCTAssertEqual(identity.uniquePrefix, "pulseloop_aabbccdd1234")
        XCTAssertEqual(identity.slug, "r02_1234_1234")
        XCTAssertEqual(identity.manufacturer, "Colmi")
        XCTAssertEqual(identity.model, "Colmi R02")
        XCTAssertEqual(identity.macAddress, "AA:BB:CC:DD:12:34")
        XCTAssertEqual(identity.swVersion, "3.00.08")

        var custom = MqttPrefs()
        custom.deviceNameOverride = "Bedroom Ring"
        let customIdentity = MqttDiscovery.resolveDeviceIdentity(device: device, prefs: custom)
        XCTAssertEqual(customIdentity.displayName, "Bedroom Ring")
        XCTAssertEqual(customIdentity.slug, "bedroom_ring")
    }

    /// The slug becomes the state topic, so it must not change with the app's language.
    func testUnnamedRingFallsBackToTheSameSlugInEveryLanguage() {
        let device = makeDevice(name: "", modelDisplayName: nil)
        let identity = MqttDiscovery.resolveDeviceIdentity(device: device, prefs: MqttPrefs())
        XCTAssertEqual(identity.model, "Colmi / Yawell ring")
        XCTAssertEqual(identity.slug, "colmi_yawell_ring_1234")
    }

    func testCapabilityAndDataGating() {
        let colmi = makeDevice()
        let emptySnap = MqttDataSnapshot()
        let colmiKeysWithoutStressData = Set(MqttDiscovery.sensorsFor(device: colmi, snapshot: emptySnap).map(\.key))
        XCTAssertTrue(colmiKeysWithoutStressData.contains("battery"))
        XCTAssertTrue(colmiKeysWithoutStressData.contains("heart_rate"))
        XCTAssertTrue(colmiKeysWithoutStressData.contains("sleep_rem"))
        XCTAssertTrue(colmiKeysWithoutStressData.contains("workout_active"))
        XCTAssertTrue(colmiKeysWithoutStressData.contains("last_sync"))
        // Stress is gated on real hardware stress data in availableKinds
        XCTAssertFalse(colmiKeysWithoutStressData.contains("stress"))
        XCTAssertFalse(colmiKeysWithoutStressData.contains("vo2_max"))

        var snapWithExtras = MqttDataSnapshot()
        snapWithExtras.availableKinds = [MeasurementKind.stress.rawValue, MeasurementKind.respiratoryRate.rawValue, MeasurementKind.vo2max.rawValue]
        snapWithExtras.restingHeartRateBpm = 56
        let colmiKeysWithExtras = Set(MqttDiscovery.sensorsFor(device: colmi, snapshot: snapWithExtras).map(\.key))
        XCTAssertTrue(colmiKeysWithExtras.contains("stress"))
        XCTAssertTrue(colmiKeysWithExtras.contains("respiratory_rate"))
        XCTAssertTrue(colmiKeysWithExtras.contains("vo2_max"))
        XCTAssertTrue(colmiKeysWithExtras.contains("resting_heart_rate"))

        let jring = makeDevice(
            name: "SMART_RING",
            deviceType: .jring,
            capabilities: [.battery, .heartRate, .bloodPressure, .bloodSugar]
        )
        let jringKeys = Set(MqttDiscovery.sensorsFor(device: jring, snapshot: emptySnap).map(\.key))
        XCTAssertTrue(jringKeys.contains("blood_pressure_systolic"))
        XCTAssertTrue(jringKeys.contains("blood_sugar"))
        XCTAssertFalse(jringKeys.contains("hrv"))
        XCTAssertFalse(jringKeys.contains("sleep_duration"))
    }

    func testBuildMessagesDiscoveryRemovalAndStateJson() throws {
        let device = makeDevice(capabilities: [.battery, .heartRate])
        var prefs = MqttPrefs(enabled: true, host: "broker.local")
        prefs.discoveredSensorKeys = ["battery", "heart_rate", "obsolete_key", "workout_active", "workout_type", "workout_duration", "last_sync"]
        prefs.lastDiscoveredDeviceSlug = "r02_1234_1234"

        let snap = MqttDataSnapshot(batteryPercent: 85, heartRateBpm: 62, workoutActive: false)
        let (messages, keys) = MqttDiscovery.buildMqttMessages(device: device, snapshot: snap, prefs: prefs)

        // Should emit 1 tombstone for obsolete_key + discovery configs + 1 state message
        let removal = messages.first { $0.topic.contains("obsolete_key") }
        XCTAssertNotNil(removal)
        XCTAssertEqual(removal?.payload, Data())
        XCTAssertEqual(removal?.retain, true)

        let binaryDiscovery = messages.first { $0.topic.contains("/binary_sensor/") && $0.topic.contains("/workout_active/config") }
        XCTAssertNotNil(binaryDiscovery)

        let stateMsg = messages.last
        XCTAssertEqual(stateMsg?.topic, "pulseloop/r02_1234_1234/state")
        let stateObj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: XCTUnwrap(stateMsg?.payload)) as? [String: Any]
        )
        XCTAssertEqual(stateObj["battery"] as? Int, 85)
        XCTAssertEqual(stateObj["heart_rate"] as? Int, 62)
        XCTAssertEqual(stateObj["workout_active"] as? Bool, false)
        XCTAssertFalse(keys.contains("obsolete_key"))
    }

    func testBleAddressHintFallbackWhenPeripheralIdentifierIsUuid() throws {
        let uuidDevice = MqttDeviceInfo(
            id: UUID(),
            name: "R02_1234",
            advertisedName: nil,
            peripheralIdentifier: "E4A1B2C3-1111-2222-3333-444455556666",
            bleAddressHint: "AA:BB:CC:DD:EE:FF",
            firmwareVersion: "1.2.3",
            wearableModelID: "colmi-r02",
            modelDisplayName: "Colmi R02",
            deviceType: .colmiR02,
            capabilities: [.battery, .heartRate],
            lastSyncAt: nil,
            lastFullSyncAt: nil
        )
        let identity = MqttDiscovery.resolveDeviceIdentity(device: uuidDevice, prefs: MqttPrefs())
        XCTAssertEqual(identity.macAddress, "AA:BB:CC:DD:EE:FF")

        let sensors = MqttDiscovery.sensorsFor(device: uuidDevice, snapshot: MqttDataSnapshot())
        let discoveryStr = MqttDiscovery.discoveryJsonString(
            descriptor: sensors.first { $0.key == "battery" }!,
            identity: identity,
            baseTopic: "pulseloop"
        )
        let discoveryObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(discoveryStr.utf8)) as? [String: Any])
        let dev = try XCTUnwrap(discoveryObj["device"] as? [String: Any])
        XCTAssertEqual(dev["sw_version"] as? String, "1.2.3")
        XCTAssertEqual(dev["connections"] as? [[String]], [["mac", "aa:bb:cc:dd:ee:ff"]])

        let activeSnap = MqttDataSnapshot(
            workoutActive: true,
            workoutType: "Outdoor Run",
            workoutDurationSeconds: 912
        )
        let stateStr = MqttDiscovery.buildStateJson(snapshot: activeSnap, activeSensors: sensors)
        let stateObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(stateStr.utf8)) as? [String: Any])
        XCTAssertEqual(stateObj["workout_active"] as? Bool, true)
        XCTAssertEqual(stateObj["workout_type"] as? String, "Outdoor Run")
        XCTAssertEqual(stateObj["workout_duration"] as? Int, 912)
    }
}
