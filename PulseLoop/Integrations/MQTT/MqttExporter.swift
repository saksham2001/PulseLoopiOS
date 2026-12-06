import Foundation
import SwiftData

nonisolated enum MqttExportResult: Equatable, Sendable {
    case success(messageCount: Int, sensorCount: Int, isLive: Bool)
    case skipped
    case failure(reason: String)
}

/// Collects the current real health snapshot from SwiftData and publishes Home Assistant
/// discovery + state messages via `MqttClient` / `MqttSessionPool`.
@MainActor
enum MqttExporter {
    private static let demoSources: Set<String> = [MeasurementSource.mock.rawValue, "demo"]

    static func run(
        context: ModelContext,
        liveWorkout: LiveWorkoutManager? = nil,
        isLive: Bool = false,
        forceDiscovery: Bool = false
    ) async -> MqttExportResult {
        let store = MqttPrefsStore.shared
        let prefs = store.prefs
        guard prefs.isConfigured else { return .skipped }
        if isLive && !prefs.liveStreamingEnabled { return .skipped }
        guard let device = realDevice(context: context) else { return .skipped }
        return await publishInternal(
            context: context,
            store: store,
            prefs: prefs,
            device: device,
            liveWorkout: liveWorkout,
            isLive: isLive,
            forceDiscovery: forceDiscovery
        )
    }

    static func testConnection(context: ModelContext) async -> MqttExportResult {
        let store = MqttPrefsStore.shared
        let prefs = store.prefs
        let trimmedHost = prefs.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty, (1...65535).contains(prefs.port) else {
            return .failure(reason: "Broker host and port are required")
        }
        let deviceId = realDevice(context: context)?.id.uuidString ?? "ios"
        let config = buildEndpointConfig(prefs: prefs, store: store, deviceId: deviceId)
        do {
            try await MqttClient.testConnection(config: config)
            store.update { $0.lastError = nil }
            return .success(messageCount: 0, sensorCount: 0, isLive: false)
        } catch is CancellationError {
            return .skipped
        } catch {
            let msg = error.localizedDescription
            store.update { $0.lastError = msg }
            return .failure(reason: "Connection failed: \(msg)")
        }
    }

    static func publishNow(
        context: ModelContext,
        liveWorkout: LiveWorkoutManager? = nil
    ) async -> MqttExportResult {
        let store = MqttPrefsStore.shared
        let prefs = store.prefs
        let trimmedHost = prefs.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty, (1...65535).contains(prefs.port) else {
            return .failure(reason: "Broker host and port are required")
        }
        guard let device = realDevice(context: context) else {
            return .failure(reason: "No paired ring found")
        }
        return await publishInternal(
            context: context,
            store: store,
            prefs: prefs,
            device: device,
            liveWorkout: liveWorkout,
            isLive: false,
            forceDiscovery: true
        )
    }

    static func clearRetainedTopics(context: ModelContext) async -> MqttExportResult {
        let store = MqttPrefsStore.shared
        let prefs = store.prefs
        let trimmedHost = prefs.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty, (1...65535).contains(prefs.port) else {
            return .failure(reason: "Broker host and port are required")
        }
        let device = realDevice(context: context)
        let info = device.map(deviceInfo(from:))
        let identity = info.map { MqttDiscovery.resolveDeviceIdentity(device: $0, prefs: prefs) }

        var keys = prefs.discoveredSensorKeys
        if let info {
            for sensor in MqttDiscovery.sensorsFor(device: info, snapshot: MqttDataSnapshot()) {
                keys.insert(sensor.key)
            }
        }

        var messageCount = 0
        if let identity, !keys.isEmpty {
            var messages = MqttDiscovery.buildRemovalMessages(
                discoveryPrefix: prefs.normalizedDiscoveryPrefix,
                uniquePrefix: identity.uniquePrefix,
                sensorKeys: keys
            )
            messages.append(MqttMessage(
                topic: MqttDiscovery.stateTopic(baseTopic: prefs.normalizedBaseTopic, identity: identity),
                payload: Data(),
                qos: 1,
                retain: true
            ))
            let config = buildEndpointConfig(prefs: prefs, store: store, deviceId: info?.id.uuidString ?? "ios")
            do {
                try await MqttClient.publishAll(config: config, messages: messages)
                messageCount = messages.count
            } catch is CancellationError {
                return .skipped
            } catch {
                let msg = error.localizedDescription
                store.update { $0.lastError = msg }
                return .failure(reason: msg)
            }
        }

        store.update {
            $0.discoveredSensorKeys = []
            $0.lastDiscoveredDeviceSlug = nil
            $0.lastPublishAt = nil
            $0.lastPublishSummary = nil
            $0.lastError = nil
        }
        return .success(messageCount: messageCount, sensorCount: keys.count, isLive: false)
    }

    // MARK: - Internal

    private static func publishInternal(
        context: ModelContext,
        store: MqttPrefsStore,
        prefs: MqttPrefs,
        device: Device,
        liveWorkout: LiveWorkoutManager?,
        isLive: Bool,
        forceDiscovery: Bool
    ) async -> MqttExportResult {
        let info = deviceInfo(from: device)
        let identity = MqttDiscovery.resolveDeviceIdentity(device: info, prefs: prefs)
        let snapshot = collectSnapshot(context: context, device: device, liveWorkout: liveWorkout)
        let (messages, sensorKeys) = MqttDiscovery.buildMqttMessages(
            device: info,
            snapshot: snapshot,
            prefs: prefs,
            forceDiscovery: forceDiscovery
        )
        guard !messages.isEmpty else { return .skipped }

        let config = buildEndpointConfig(prefs: prefs, store: store, deviceId: device.id.uuidString)
        do {
            if isLive {
                try await MqttSessionPool.shared.publish(config: config, messages: messages)
            } else {
                try await MqttClient.publishAll(config: config, messages: messages)
            }
            let now = Date()
            let suffix = isLive ? " (live)" : ""
            store.update {
                $0.discoveredSensorKeys = sensorKeys
                $0.lastDiscoveredDeviceSlug = identity.slug
                $0.lastPublishAt = now
                $0.lastPublishSummary = "\(messages.count) message(s), \(sensorKeys.count) sensor(s)\(suffix)"
                $0.lastError = nil
            }
            return .success(messageCount: messages.count, sensorCount: sensorKeys.count, isLive: isLive)
        } catch is CancellationError {
            return .skipped
        } catch {
            let msg = error.localizedDescription
            store.update { $0.lastError = msg }
            return .failure(reason: msg)
        }
    }

    static func deviceInfo(from device: Device) -> MqttDeviceInfo {
        let modelName = WearableModel.model(id: device.wearableModelID)?.displayName
        return MqttDeviceInfo(
            id: device.id,
            name: device.name,
            advertisedName: device.advertisedName,
            peripheralIdentifier: device.peripheralIdentifier,
            bleAddressHint: device.bleAddressHint,
            firmwareVersion: device.firmwareVersion,
            wearableModelID: device.wearableModelID,
            modelDisplayName: modelName,
            deviceType: device.deviceType,
            capabilities: device.capabilities,
            lastSyncAt: device.lastSyncAt,
            lastFullSyncAt: device.lastFullSyncAt
        )
    }

    internal static func realDevice(context: ModelContext) -> Device? {
        guard let device = DeviceRepository.current(context: context) else { return nil }
        if device.name == "Demo Ring" || device.advertisedName == "Demo Ring" { return nil }
        return device
    }

    internal static func buildEndpointConfig(
        prefs: MqttPrefs,
        store: MqttPrefsStore,
        deviceId: String
    ) -> MqttEndpointConfig {
        let cleaned = deviceId.replacingOccurrences(of: "-", with: "")
        let suffix = String(cleaned.suffix(12))
        let clientId = String(("pl_" + suffix).prefix(23))
        return MqttEndpointConfig(
            host: prefs.host,
            port: prefs.port,
            useTls: prefs.useTls,
            transport: prefs.transport,
            wsPath: prefs.normalizedWsPath,
            username: prefs.username,
            password: store.getPassword(),
            clientId: clientId
        )
    }

    internal static func collectSnapshot(
        context: ModelContext,
        device: Device,
        liveWorkout: LiveWorkoutManager?
    ) -> MqttDataSnapshot {
        let mockRaw = MeasurementSource.mock.rawValue
        let demoRaw = "demo"
        var availableKinds = Set<String>()
        var latestByKind: [String: Double] = [:]
        for kind in MeasurementKind.allCases {
            let kindRaw = kind.rawValue
            var desc = FetchDescriptor<Measurement>(
                predicate: #Predicate {
                    $0.kindRaw == kindRaw && $0.sourceRaw != mockRaw && $0.sourceRaw != demoRaw
                },
                sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
            )
            desc.fetchLimit = 1
            if let latest = (try? context.fetch(desc))?.first {
                availableKinds.insert(kindRaw)
                latestByKind[kindRaw] = latest.value
            }
        }

        func round1(_ value: Double) -> Double {
            (value * 10).rounded() / 10
        }

        var heartRateBpm = latestByKind[MeasurementKind.heartRate.rawValue].map { Int($0.rounded()) }
        var spo2Percent = latestByKind[MeasurementKind.spo2.rawValue].map { Int($0.rounded()) }
        let hrvMs = latestByKind[MeasurementKind.hrv.rawValue].map(round1)
        let stressScore = availableKinds.contains(MeasurementKind.stress.rawValue)
            ? latestByKind[MeasurementKind.stress.rawValue].map { Int($0.rounded()) }
            : nil
        let temperatureCelsius = latestByKind[MeasurementKind.temperature.rawValue].map(round1)
        let bpSystolic = latestByKind[MeasurementKind.bloodPressureSystolic.rawValue].map { Int($0.rounded()) }
        let bpDiastolic = latestByKind[MeasurementKind.bloodPressureDiastolic.rawValue].map { Int($0.rounded()) }
        let bloodSugar = latestByKind[MeasurementKind.bloodSugar.rawValue].map(round1)
        let respRate = availableKinds.contains(MeasurementKind.respiratoryRate.rawValue)
            ? latestByKind[MeasurementKind.respiratoryRate.rawValue].map(round1)
            : nil
        let vo2Max = latestByKind[MeasurementKind.vo2max.rawValue].map(round1)

        let profile = (try? context.fetch(FetchDescriptor<UserProfile>()))?.first
        let restingHr = profile?.hrRestingBaseline.map { Int($0.rounded()) }

        // Today's real activity
        let startOfToday = Calendar.current.startOfDay(for: Date())
        let todayActivity = (try? context.fetch(FetchDescriptor<ActivityDaily>(
            predicate: #Predicate { $0.date == startOfToday }
        )))?.first(where: { !demoSources.contains($0.source) })

        let profileValues = MetricsProfileValues(
            sex: profile?.sex,
            age: profile?.age,
            weightKg: profile?.weightKg,
            heightCm: profile?.heightCm
        )
        let calories = todayActivity?.effectiveCalories(profile: profileValues)?.rounded()

        // Last night's sleep
        let nightKey = SleepService.dayReferenceNight()
        let sleepSession = ((try? context.fetch(FetchDescriptor<SleepSession>(
            predicate: #Predicate { $0.date == nightKey }
        ))) ?? [])
            .filter { $0.totalMinutes > 0 }
            .max(by: { $0.totalMinutes < $1.totalMinutes })

        var sleepScore: Int? = nil
        var sleepDeep: Int? = nil
        var sleepLight: Int? = nil
        var sleepRem: Int? = nil
        var sleepAwake: Int? = nil
        if let sleepSession {
            let summary = SleepService.summary(for: sleepSession, context: context)
            sleepScore = SleepScore.calculate(summary).score
            sleepDeep = summary.deepMinutes
            sleepLight = summary.lightMinutes
            sleepRem = summary.blocks
                .filter { $0.stage == .rem }
                .reduce(0) { $0 + $1.durationMinutes }
            sleepAwake = summary.awakeMinutes
        }

        // Active workout
        let recordingRaw = ActivitySessionStatus.recording.rawValue
        let pausedRaw = ActivitySessionStatus.paused.rawValue
        var activeDesc = FetchDescriptor<ActivitySession>(
            predicate: #Predicate { $0.statusRaw == recordingRaw || $0.statusRaw == pausedRaw },
            sortBy: [SortDescriptor(\.startedAt, order: .reverse)]
        )
        activeDesc.fetchLimit = 1
        let activeSession = (try? context.fetch(activeDesc))?.first
        let liveStats = liveWorkout?.stats
        let workoutActive = activeSession != nil || liveStats != nil

        if let liveStats {
            if let hr = liveStats.lastHR?.value {
                heartRateBpm = hr
            }
            if let spo2 = liveStats.lastSpO2?.value {
                spo2Percent = spo2
            }
        }

        let workoutType = activeSession?.type
            .replacingOccurrences(of: "_", with: " ")
            .capitalized
        let workoutDurationSeconds: Int?
        if let activeSession {
            workoutDurationSeconds = max(0, Int(Date().timeIntervalSince(activeSession.startedAt)))
        } else {
            workoutDurationSeconds = nil
        }

        let latestSyncDate = [device.lastSyncAt, device.lastFullSyncAt].compactMap { $0 }.max()
        let lastSyncIso = latestSyncDate?.formatted(.iso8601)

        return MqttDataSnapshot(
            batteryPercent: device.batteryPercent,
            heartRateBpm: heartRateBpm,
            restingHeartRateBpm: restingHr,
            spo2Percent: spo2Percent,
            hrvMs: hrvMs,
            stressScore: stressScore,
            temperatureCelsius: temperatureCelsius,
            steps: todayActivity?.steps,
            caloriesKcal: calories,
            distanceMeters: todayActivity.map { Int($0.distanceMeters.rounded()) },
            activeMinutes: todayActivity?.activeMinutes,
            sleepTotalMinutes: sleepSession?.totalMinutes,
            sleepScore: sleepScore,
            sleepDeepMinutes: sleepDeep,
            sleepLightMinutes: sleepLight,
            sleepRemMinutes: sleepRem,
            sleepAwakeMinutes: sleepAwake,
            bpSystolicMmhg: bpSystolic,
            bpDiastolicMmhg: bpDiastolic,
            bloodSugarMmol: bloodSugar,
            respiratoryRateBrpm: respRate,
            vo2Max: vo2Max,
            workoutActive: workoutActive,
            workoutType: workoutType,
            workoutDurationSeconds: workoutDurationSeconds,
            lastSyncIso: lastSyncIso,
            availableKinds: availableKinds
        )
    }
}
