import Foundation

/// Pure-Swift MQTT state and Home Assistant auto-discovery payload generation.
///
/// No SwiftData or UI dependencies so unit tests can exercise the full discovery and payload
/// matrix directly.
nonisolated struct MqttDeviceInfo: Equatable, Sendable {
    let id: UUID
    let name: String
    let advertisedName: String?
    let peripheralIdentifier: String?
    let bleAddressHint: String?
    let firmwareVersion: String?
    let wearableModelID: String?
    let modelDisplayName: String?
    let deviceType: RingDeviceType
    let capabilities: Set<WearableCapability>
    let lastSyncAt: Date?
    let lastFullSyncAt: Date?
}

nonisolated struct MqttDeviceIdentity: Equatable, Sendable {
    let uniquePrefix: String
    let slug: String
    let displayName: String
    let manufacturer: String
    let model: String
    let swVersion: String?
    let macAddress: String?
}

nonisolated struct MqttSensorDescriptor: Equatable, Sendable {
    let key: String
    let component: String
    let name: String
    let jsonField: String
    let unit: String?
    let deviceClass: String?
    let stateClass: String?
    let icon: String?
    let entityCategory: String?
    let suggestedDisplayPrecision: Int?
    let payloadOn: String?
    let payloadOff: String?
    let valueTemplate: String?

    init(
        key: String,
        component: String = "sensor",
        name: String,
        jsonField: String,
        unit: String? = nil,
        deviceClass: String? = nil,
        stateClass: String? = nil,
        icon: String? = nil,
        entityCategory: String? = nil,
        suggestedDisplayPrecision: Int? = nil,
        payloadOn: String? = nil,
        payloadOff: String? = nil,
        valueTemplate: String? = nil
    ) {
        self.key = key
        self.component = component
        self.name = name
        self.jsonField = jsonField
        self.unit = unit
        self.deviceClass = deviceClass
        self.stateClass = stateClass
        self.icon = icon
        self.entityCategory = entityCategory
        self.suggestedDisplayPrecision = suggestedDisplayPrecision
        self.payloadOn = payloadOn
        self.payloadOff = payloadOff
        self.valueTemplate = valueTemplate
    }
}

nonisolated struct MqttDataSnapshot: Equatable, Sendable {
    var batteryPercent: Int? = nil
    var heartRateBpm: Int? = nil
    var restingHeartRateBpm: Int? = nil
    var spo2Percent: Int? = nil
    var hrvMs: Double? = nil
    var stressScore: Int? = nil
    var temperatureCelsius: Double? = nil
    var steps: Int? = nil
    var caloriesKcal: Double? = nil
    var distanceMeters: Int? = nil
    var activeMinutes: Int? = nil
    var sleepTotalMinutes: Int? = nil
    var sleepScore: Int? = nil
    var sleepDeepMinutes: Int? = nil
    var sleepLightMinutes: Int? = nil
    var sleepRemMinutes: Int? = nil
    var sleepAwakeMinutes: Int? = nil
    var bpSystolicMmhg: Int? = nil
    var bpDiastolicMmhg: Int? = nil
    var bloodSugarMmol: Double? = nil
    var respiratoryRateBrpm: Double? = nil
    var vo2Max: Double? = nil
    var workoutActive: Bool = false
    var workoutType: String? = nil
    var workoutDurationSeconds: Int? = nil
    var lastSyncIso: String? = nil
    var availableKinds: Set<String> = []
}

nonisolated enum MqttDiscovery {
    private static let macRegex = try! Regex("^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$")

    // MARK: - Slug & identity helpers

    static func sanitizeSlug(_ raw: String) -> String {
        let lower = raw.lowercased()
        var out = ""
        var prevUnderscore = false
        for scalar in lower.unicodeScalars {
            let isAlnum = (scalar.value >= 97 && scalar.value <= 122) || (scalar.value >= 48 && scalar.value <= 57)
            if isAlnum {
                out.unicodeScalars.append(scalar)
                prevUnderscore = false
            } else if !prevUnderscore && !out.isEmpty {
                out.append("_")
                prevUnderscore = true
            }
        }
        while out.hasSuffix("_") { out.removeLast() }
        return out.isEmpty ? "ring" : out
    }

    static func resolveDeviceIdentity(device: MqttDeviceInfo, prefs: MqttPrefs) -> MqttDeviceIdentity {
        let model = device.modelDisplayName ?? device.deviceType.displayName

        let manufacturer: String
        switch device.deviceType {
        case .colmiR02, .colmiSmartHealth, .crp:
            manufacturer = "Colmi"
        case .ycbt:
            manufacturer = "YCBT"
        case .rwfit:
            manufacturer = "RWfit"
        default:
            manufacturer = "Smart Ring"
        }

        let rawIdentifier = (device.peripheralIdentifier ?? device.bleAddressHint ?? device.id.uuidString)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let idDigits = rawIdentifier.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let fallbackDigits = device.id.uuidString.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let resolvedDigits = idDigits.isEmpty ? fallbackDigits : idDigits

        let uniquePrefix = "pulseloop_\(resolvedDigits)"
        let shortSuffix = resolvedDigits.isEmpty ? "ring" : String(resolvedDigits.suffix(4))

        let overrideName = prefs.deviceNameOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName: String
        if !overrideName.isEmpty {
            displayName = overrideName
        } else {
            let trimmedName = device.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedName.isEmpty {
                displayName = trimmedName
            } else if let adv = device.advertisedName?.trimmingCharacters(in: .whitespacesAndNewlines), !adv.isEmpty {
                displayName = adv
            } else {
                displayName = model
            }
        }

        let slug = overrideName.isEmpty
            ? sanitizeSlug("\(displayName)_\(shortSuffix)")
            : sanitizeSlug(overrideName)

        let macAddress = [device.peripheralIdentifier, device.bleAddressHint]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { (try? macRegex.wholeMatch(in: $0)) != nil }

        let swVersion = device.firmwareVersion?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedSw = (swVersion?.isEmpty == false) ? swVersion : nil

        return MqttDeviceIdentity(
            uniquePrefix: uniquePrefix,
            slug: slug,
            displayName: displayName,
            manufacturer: manufacturer,
            model: model,
            swVersion: resolvedSw,
            macAddress: macAddress
        )
    }

    // MARK: - Topic helpers

    static func stateTopic(baseTopic: String, identity: MqttDeviceIdentity) -> String {
        let base = baseTopic.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return "\(base.isEmpty ? "pulseloop" : base)/\(identity.slug)/state"
    }

    static func discoveryTopic(
        discoveryPrefix: String,
        descriptor: MqttSensorDescriptor,
        identity: MqttDeviceIdentity
    ) -> String {
        let prefix = discoveryPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return "\(prefix.isEmpty ? "homeassistant" : prefix)/\(descriptor.component)/\(identity.uniquePrefix)/\(descriptor.key)/config"
    }

    static func componentForKey(_ key: String) -> String {
        key == "workout_active" ? "binary_sensor" : "sensor"
    }

    // MARK: - Sensor descriptors (strict capability + data gating)

    static func sensorsFor(device: MqttDeviceInfo, snapshot: MqttDataSnapshot) -> [MqttSensorDescriptor] {
        let caps = device.capabilities
        var sensors: [MqttSensorDescriptor] = []

        let workoutRelevant = caps.contains(.heartRate) ||
            snapshot.workoutActive ||
            snapshot.workoutType != nil

        if caps.contains(.battery) {
            sensors.append(MqttSensorDescriptor(
                key: "battery",
                name: "Battery",
                jsonField: "battery",
                unit: "%",
                deviceClass: "battery",
                stateClass: "measurement",
                icon: "mdi:battery"
            ))
        }

        if caps.contains(.heartRate) || caps.contains(.manualHeartRate) {
            sensors.append(MqttSensorDescriptor(
                key: "heart_rate",
                name: "Heart Rate",
                jsonField: "heart_rate",
                unit: "bpm",
                stateClass: "measurement",
                icon: "mdi:heart-pulse"
            ))
        }

        if (caps.contains(.heartRate) || caps.contains(.manualHeartRate)),
           snapshot.restingHeartRateBpm != nil {
            sensors.append(MqttSensorDescriptor(
                key: "resting_heart_rate",
                name: "Resting Heart Rate",
                jsonField: "resting_heart_rate",
                unit: "bpm",
                stateClass: "measurement",
                icon: "mdi:heart-outline"
            ))
        }

        if caps.contains(.spo2) || caps.contains(.spo2History) || caps.contains(.manualSpo2) {
            sensors.append(MqttSensorDescriptor(
                key: "spo2",
                name: "Blood Oxygen",
                jsonField: "spo2",
                unit: "%",
                stateClass: "measurement",
                icon: "mdi:water-percent"
            ))
        }

        if caps.contains(.hrv) || caps.contains(.manualHrv) {
            sensors.append(MqttSensorDescriptor(
                key: "hrv",
                name: "HRV",
                jsonField: "hrv",
                unit: "ms",
                stateClass: "measurement",
                icon: "mdi:heart-flash",
                suggestedDisplayPrecision: 1
            ))
        }

        // Only expose stress when real hardware stress readings exist.
        if (caps.contains(.stress) || caps.contains(.manualStress)),
           snapshot.availableKinds.contains(MeasurementKind.stress.rawValue) {
            sensors.append(MqttSensorDescriptor(
                key: "stress",
                name: "Stress",
                jsonField: "stress",
                stateClass: "measurement",
                icon: "mdi:emoticon-neutral-outline"
            ))
        }

        if caps.contains(.temperature) || caps.contains(.manualTemperature) {
            sensors.append(MqttSensorDescriptor(
                key: "temperature",
                name: "Skin Temperature",
                jsonField: "temperature",
                unit: "°C",
                deviceClass: "temperature",
                stateClass: "measurement",
                suggestedDisplayPrecision: 1
            ))
        }

        if caps.contains(.steps) {
            sensors.append(MqttSensorDescriptor(
                key: "steps",
                name: "Steps",
                jsonField: "steps",
                unit: "steps",
                stateClass: "total_increasing",
                icon: "mdi:walk"
            ))
            sensors.append(MqttSensorDescriptor(
                key: "calories",
                name: "Calories",
                jsonField: "calories",
                unit: "kcal",
                stateClass: "total_increasing",
                icon: "mdi:fire",
                suggestedDisplayPrecision: 0
            ))
            sensors.append(MqttSensorDescriptor(
                key: "distance",
                name: "Distance",
                jsonField: "distance",
                unit: "m",
                deviceClass: "distance",
                stateClass: "total_increasing",
                icon: "mdi:map-marker-distance"
            ))
            sensors.append(MqttSensorDescriptor(
                key: "active_minutes",
                name: "Active Minutes",
                jsonField: "active_minutes",
                unit: "min",
                deviceClass: "duration",
                stateClass: "total_increasing",
                icon: "mdi:run"
            ))
        }

        if caps.contains(.sleep) {
            sensors.append(MqttSensorDescriptor(
                key: "sleep_duration",
                name: "Sleep Duration",
                jsonField: "sleep_duration",
                unit: "min",
                deviceClass: "duration",
                stateClass: "measurement",
                icon: "mdi:sleep"
            ))
            sensors.append(MqttSensorDescriptor(
                key: "sleep_score",
                name: "Sleep Score",
                jsonField: "sleep_score",
                stateClass: "measurement",
                icon: "mdi:star-circle-outline"
            ))
            sensors.append(MqttSensorDescriptor(
                key: "sleep_deep",
                name: "Deep Sleep",
                jsonField: "sleep_deep",
                unit: "min",
                deviceClass: "duration",
                stateClass: "measurement",
                icon: "mdi:power-sleep"
            ))
            sensors.append(MqttSensorDescriptor(
                key: "sleep_light",
                name: "Light Sleep",
                jsonField: "sleep_light",
                unit: "min",
                deviceClass: "duration",
                stateClass: "measurement",
                icon: "mdi:weather-night"
            ))
            if caps.contains(.remSleep) {
                sensors.append(MqttSensorDescriptor(
                    key: "sleep_rem",
                    name: "REM Sleep",
                    jsonField: "sleep_rem",
                    unit: "min",
                    deviceClass: "duration",
                    stateClass: "measurement",
                    icon: "mdi:eye-outline"
                ))
            }
            sensors.append(MqttSensorDescriptor(
                key: "sleep_awake",
                name: "Awake Sleep",
                jsonField: "sleep_awake",
                unit: "min",
                deviceClass: "duration",
                stateClass: "measurement",
                icon: "mdi:sleep-off"
            ))
        }

        if caps.contains(.bloodPressure) || caps.contains(.manualBloodPressure) {
            sensors.append(MqttSensorDescriptor(
                key: "blood_pressure_systolic",
                name: "Blood Pressure Systolic",
                jsonField: "blood_pressure_systolic",
                unit: "mmHg",
                stateClass: "measurement",
                icon: "mdi:blood-bag"
            ))
            sensors.append(MqttSensorDescriptor(
                key: "blood_pressure_diastolic",
                name: "Blood Pressure Diastolic",
                jsonField: "blood_pressure_diastolic",
                unit: "mmHg",
                stateClass: "measurement",
                icon: "mdi:blood-bag"
            ))
        }

        if caps.contains(.bloodSugar) {
            sensors.append(MqttSensorDescriptor(
                key: "blood_sugar",
                name: "Blood Glucose",
                jsonField: "blood_sugar",
                unit: MeasurementKind.bloodSugar.unit,
                deviceClass: "blood_glucose_concentration",
                stateClass: "measurement",
                suggestedDisplayPrecision: 1
            ))
        }

        if snapshot.availableKinds.contains(MeasurementKind.respiratoryRate.rawValue) {
            sensors.append(MqttSensorDescriptor(
                key: "respiratory_rate",
                name: "Respiratory Rate",
                jsonField: "respiratory_rate",
                unit: "breaths/min",
                stateClass: "measurement",
                icon: "mdi:lungs",
                suggestedDisplayPrecision: 1
            ))
        }

        if snapshot.availableKinds.contains(MeasurementKind.vo2max.rawValue) {
            sensors.append(MqttSensorDescriptor(
                key: "vo2_max",
                name: "VO2 Max",
                jsonField: "vo2_max",
                unit: "mL/kg/min",
                stateClass: "measurement",
                icon: "mdi:lungs",
                suggestedDisplayPrecision: 1
            ))
        }

        if workoutRelevant {
            sensors.append(MqttSensorDescriptor(
                key: "workout_active",
                component: "binary_sensor",
                name: "Workout Active",
                jsonField: "workout_active",
                deviceClass: "running",
                icon: "mdi:run-fast",
                payloadOn: "ON",
                payloadOff: "OFF",
                valueTemplate: "{{ 'ON' if value_json.get('workout_active') else 'OFF' }}"
            ))
            sensors.append(MqttSensorDescriptor(
                key: "workout_type",
                name: "Workout Type",
                jsonField: "workout_type",
                icon: "mdi:dumbbell"
            ))
            sensors.append(MqttSensorDescriptor(
                key: "workout_duration",
                name: "Workout Duration",
                jsonField: "workout_duration",
                unit: "s",
                deviceClass: "duration",
                stateClass: "measurement",
                icon: "mdi:timer-outline"
            ))
        }

        // Always included: diagnostic sync timestamp.
        sensors.append(MqttSensorDescriptor(
            key: "last_sync",
            name: "Last Sync",
            jsonField: "last_sync",
            deviceClass: "timestamp",
            icon: "mdi:sync",
            entityCategory: "diagnostic"
        ))

        return sensors
    }

    // MARK: - Discovery & state payloads

    static func discoveryJsonString(
        descriptor: MqttSensorDescriptor,
        identity: MqttDeviceIdentity,
        baseTopic: String
    ) -> String {
        var deviceDict: [String: Any] = [
            "identifiers": [identity.uniquePrefix],
            "name": identity.displayName,
            "manufacturer": identity.manufacturer,
            "model": identity.model,
        ]
        if let sw = identity.swVersion {
            deviceDict["sw_version"] = sw
        }
        if let mac = identity.macAddress {
            deviceDict["connections"] = [["mac", mac.lowercased()]]
        }

        var root: [String: Any] = [
            "name": descriptor.name,
            "unique_id": "\(identity.uniquePrefix)_\(descriptor.key)",
            "object_id": "\(identity.slug)_\(descriptor.key)",
            "state_topic": stateTopic(baseTopic: baseTopic, identity: identity),
            "value_template": descriptor.valueTemplate ?? "{{ value_json.get('\(descriptor.jsonField)') }}",
            "device": deviceDict,
        ]
        if let unit = descriptor.unit { root["unit_of_measurement"] = unit }
        if let dc = descriptor.deviceClass { root["device_class"] = dc }
        if let sc = descriptor.stateClass { root["state_class"] = sc }
        if let icon = descriptor.icon { root["icon"] = icon }
        if let ec = descriptor.entityCategory { root["entity_category"] = ec }
        if let prec = descriptor.suggestedDisplayPrecision { root["suggested_display_precision"] = prec }
        if let on = descriptor.payloadOn { root["payload_on"] = on }
        if let off = descriptor.payloadOff { root["payload_off"] = off }

        return encodeSortedJson(root)
    }

    static func buildDiscoveryMessages(
        identity: MqttDeviceIdentity,
        sensors: [MqttSensorDescriptor],
        prefs: MqttPrefs
    ) -> [MqttMessage] {
        let baseTopic = prefs.normalizedBaseTopic
        let discoveryPrefix = prefs.normalizedDiscoveryPrefix
        return sensors.map { descriptor in
            MqttMessage(
                topic: discoveryTopic(discoveryPrefix: discoveryPrefix, descriptor: descriptor, identity: identity),
                payload: discoveryJsonString(descriptor: descriptor, identity: identity, baseTopic: baseTopic),
                qos: 1,
                retain: true
            )
        }
    }

    static func buildRemovalMessages(
        discoveryPrefix: String,
        uniquePrefix: String,
        sensorKeys: some Sequence<String>
    ) -> [MqttMessage] {
        let trimmed = discoveryPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let prefix = trimmed.isEmpty ? "homeassistant" : trimmed
        return sensorKeys.sorted().map { key in
            MqttMessage(
                topic: "\(prefix)/\(componentForKey(key))/\(uniquePrefix)/\(key)/config",
                payload: Data(),
                qos: 1,
                retain: true
            )
        }
    }

    static func buildStateJson(snapshot: MqttDataSnapshot, activeSensors: [MqttSensorDescriptor]) -> String {
        let activeFields = Set(activeSensors.map(\.jsonField))
        var dict: [String: Any] = [:]

        if activeFields.contains("battery"), let v = snapshot.batteryPercent { dict["battery"] = v }
        if activeFields.contains("heart_rate"), let v = snapshot.heartRateBpm { dict["heart_rate"] = v }
        if activeFields.contains("resting_heart_rate"), let v = snapshot.restingHeartRateBpm { dict["resting_heart_rate"] = v }
        if activeFields.contains("spo2"), let v = snapshot.spo2Percent { dict["spo2"] = v }
        if activeFields.contains("hrv"), let v = snapshot.hrvMs { dict["hrv"] = v }
        if activeFields.contains("stress"), let v = snapshot.stressScore { dict["stress"] = v }
        if activeFields.contains("temperature"), let v = snapshot.temperatureCelsius { dict["temperature"] = v }
        if activeFields.contains("steps"), let v = snapshot.steps { dict["steps"] = v }
        if activeFields.contains("calories"), let v = snapshot.caloriesKcal { dict["calories"] = v }
        if activeFields.contains("distance"), let v = snapshot.distanceMeters { dict["distance"] = v }
        if activeFields.contains("active_minutes"), let v = snapshot.activeMinutes { dict["active_minutes"] = v }
        if activeFields.contains("sleep_duration"), let v = snapshot.sleepTotalMinutes { dict["sleep_duration"] = v }
        if activeFields.contains("sleep_score"), let v = snapshot.sleepScore { dict["sleep_score"] = v }
        if activeFields.contains("sleep_deep"), let v = snapshot.sleepDeepMinutes { dict["sleep_deep"] = v }
        if activeFields.contains("sleep_light"), let v = snapshot.sleepLightMinutes { dict["sleep_light"] = v }
        if activeFields.contains("sleep_rem"), let v = snapshot.sleepRemMinutes { dict["sleep_rem"] = v }
        if activeFields.contains("sleep_awake"), let v = snapshot.sleepAwakeMinutes { dict["sleep_awake"] = v }
        if activeFields.contains("blood_pressure_systolic"), let v = snapshot.bpSystolicMmhg { dict["blood_pressure_systolic"] = v }
        if activeFields.contains("blood_pressure_diastolic"), let v = snapshot.bpDiastolicMmhg { dict["blood_pressure_diastolic"] = v }
        if activeFields.contains("blood_sugar"), let v = snapshot.bloodSugarMmol { dict["blood_sugar"] = v }
        if activeFields.contains("respiratory_rate"), let v = snapshot.respiratoryRateBrpm { dict["respiratory_rate"] = v }
        if activeFields.contains("vo2_max"), let v = snapshot.vo2Max { dict["vo2_max"] = v }
        if activeFields.contains("workout_active") { dict["workout_active"] = snapshot.workoutActive }
        if activeFields.contains("workout_type"), let v = snapshot.workoutType { dict["workout_type"] = v }
        if activeFields.contains("workout_duration"), let v = snapshot.workoutDurationSeconds { dict["workout_duration"] = v }
        if activeFields.contains("last_sync"), let v = snapshot.lastSyncIso { dict["last_sync"] = v }

        return encodeSortedJson(dict)
    }

    static func buildMqttMessages(
        device: MqttDeviceInfo,
        snapshot: MqttDataSnapshot,
        prefs: MqttPrefs,
        forceDiscovery: Bool = false
    ) -> (messages: [MqttMessage], sensorKeys: Set<String>) {
        let identity = resolveDeviceIdentity(device: device, prefs: prefs)
        let sensors = sensorsFor(device: device, snapshot: snapshot)
        let sensorKeys = Set(sensors.map(\.key))

        var messages: [MqttMessage] = []
        let needsDiscovery = forceDiscovery ||
            sensorKeys != prefs.discoveredSensorKeys ||
            identity.slug != prefs.lastDiscoveredDeviceSlug

        if needsDiscovery {
            let staleKeys = prefs.discoveredSensorKeys.subtracting(sensorKeys)
            if !staleKeys.isEmpty {
                messages.append(contentsOf: buildRemovalMessages(
                    discoveryPrefix: prefs.normalizedDiscoveryPrefix,
                    uniquePrefix: identity.uniquePrefix,
                    sensorKeys: staleKeys
                ))
            }
            messages.append(contentsOf: buildDiscoveryMessages(
                identity: identity,
                sensors: sensors,
                prefs: prefs
            ))
        }

        messages.append(MqttMessage(
            topic: stateTopic(baseTopic: prefs.normalizedBaseTopic, identity: identity),
            payload: buildStateJson(snapshot: snapshot, activeSensors: sensors),
            qos: 1,
            retain: true
        ))

        return (messages, sensorKeys)
    }

    private static func encodeSortedJson(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let string = String(data: data, encoding: .utf8)
        else { return "{}" }
        return string
    }
}
