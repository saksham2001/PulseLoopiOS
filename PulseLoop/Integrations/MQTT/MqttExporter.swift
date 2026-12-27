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
        let vitals = collectLatestVitals(context: context)
        let profile = ProfileRepository.profile(context: context)
        let activity = collectTodayActivity(context: context, profile: profile)
        let sleep = collectLastSleep(context: context)
        let workout = collectWorkoutState(context: context, liveWorkout: liveWorkout)

        let latestSyncDate = [device.lastSyncAt, device.lastFullSyncAt].compactMap { $0 }.max()

        return MqttDataSnapshot(
            batteryPercent: device.batteryPercent,
            heartRateBpm: workout.liveHeartRate ?? vitals.heartRateBpm,
            restingHeartRateBpm: profile?.hrRestingBaseline.map { Int($0.rounded()) },
            spo2Percent: workout.liveSpo2 ?? vitals.spo2Percent,
            hrvMs: vitals.hrvMs,
            stressScore: vitals.stressScore,
            temperatureCelsius: vitals.temperatureCelsius,
            steps: activity.steps,
            caloriesKcal: activity.caloriesKcal,
            distanceMeters: activity.distanceMeters,
            activeMinutes: activity.activeMinutes,
            sleepTotalMinutes: sleep.totalMinutes,
            sleepScore: sleep.score,
            sleepDeepMinutes: sleep.deep,
            sleepLightMinutes: sleep.light,
            sleepRemMinutes: sleep.rem,
            sleepAwakeMinutes: sleep.awake,
            bpSystolicMmhg: vitals.bpSystolic,
            bpDiastolicMmhg: vitals.bpDiastolic,
            bloodSugarMmol: vitals.bloodSugar,
            respiratoryRateBrpm: vitals.respRate,
            vo2Max: vitals.vo2Max,
            workoutActive: workout.active,
            workoutType: workout.type,
            workoutDurationSeconds: workout.durationSeconds,
            lastSyncIso: latestSyncDate?.formatted(.iso8601),
            availableKinds: vitals.availableKinds
        )
    }

    private struct VitalSnapshotValues {
        var availableKinds = Set<String>()
        var heartRateBpm: Int?
        var spo2Percent: Int?
        var hrvMs: Double?
        var stressScore: Int?
        var temperatureCelsius: Double?
        var bpSystolic: Int?
        var bpDiastolic: Int?
        var bloodSugar: Double?
        var respRate: Double?
        var vo2Max: Double?
    }

    private static func collectLatestVitals(context: ModelContext) -> VitalSnapshotValues {
        var availableKinds = Set<String>()
        var latestByKind: [String: Double] = [:]
        let demo = Array(demoSources)
        // The store applies `fetchLimit` before unsaved edits are merged in, so an unsaved change or delete
        // of the newest row would come back as "no reading". Each such edit can hide at most one row.
        let unsavedEdits = (context.changedModelsArray + context.deletedModelsArray).filter { $0 is Measurement }.count
        for kind in MeasurementKind.allCases {
            let kindRaw = kind.rawValue
            var desc = FetchDescriptor<Measurement>(
                predicate: #Predicate { $0.kindRaw == kindRaw && !demo.contains($0.sourceRaw) },
                sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
            )
            desc.fetchLimit = 1 + unsavedEdits
            if let latest = (try? context.fetch(desc))?.first {
                availableKinds.insert(kindRaw)
                latestByKind[kindRaw] = latest.value
            }
        }
        func round1(_ value: Double) -> Double { (value * 10).rounded() / 10 }
        return VitalSnapshotValues(
            availableKinds: availableKinds,
            heartRateBpm: latestByKind[MeasurementKind.heartRate.rawValue].map { Int($0.rounded()) },
            spo2Percent: latestByKind[MeasurementKind.spo2.rawValue].map { Int($0.rounded()) },
            hrvMs: latestByKind[MeasurementKind.hrv.rawValue].map(round1),
            stressScore: latestByKind[MeasurementKind.stress.rawValue].map { Int($0.rounded()) },
            temperatureCelsius: latestByKind[MeasurementKind.temperature.rawValue].map(round1),
            bpSystolic: latestByKind[MeasurementKind.bloodPressureSystolic.rawValue].map { Int($0.rounded()) },
            bpDiastolic: latestByKind[MeasurementKind.bloodPressureDiastolic.rawValue].map { Int($0.rounded()) },
            bloodSugar: latestByKind[MeasurementKind.bloodSugar.rawValue].map(round1),
            respRate: latestByKind[MeasurementKind.respiratoryRate.rawValue].map(round1),
            vo2Max: latestByKind[MeasurementKind.vo2max.rawValue].map(round1)
        )
    }

    private struct ActivitySnapshotValues {
        var steps: Int?
        var caloriesKcal: Double?
        var distanceMeters: Int?
        var activeMinutes: Int?
    }

    private struct SleepSnapshotValues {
        var totalMinutes: Int?
        var score: Int?
        var deep: Int?
        var light: Int?
        var rem: Int?
        var awake: Int?
    }

    private struct WorkoutSnapshotValues {
        var active: Bool
        var type: String?
        var durationSeconds: Int?
        var liveHeartRate: Int?
        var liveSpo2: Int?
    }

    private static func collectTodayActivity(
        context: ModelContext,
        profile: UserProfile?
    ) -> ActivitySnapshotValues {
        let startOfToday = Calendar.current.startOfDay(for: Date())
        let row = MetricsRepository.activity(on: startOfToday, context: context)
            .flatMap { demoSources.contains($0.source) ? nil : $0 }
        let profileValues = MetricsProfileValues(
            sex: profile?.sex,
            age: profile?.age,
            weightKg: profile?.weightKg,
            heightCm: profile?.heightCm
        )
        return ActivitySnapshotValues(
            steps: row?.steps,
            caloriesKcal: row?.effectiveCalories(profile: profileValues)?.rounded(),
            distanceMeters: row.map { Int($0.distanceMeters.rounded()) },
            activeMinutes: row?.activeMinutes
        )
    }

    private static func collectLastSleep(
        context: ModelContext
    ) -> SleepSnapshotValues {
        let nightKey = SleepService.dayReferenceNight()
        let calendar = Calendar.current
        let sleepSession = SleepRepository.sessions(context: context)
            .filter { calendar.isDate($0.date, inSameDayAs: nightKey) && $0.totalMinutes > 0 }
            .max(by: { $0.totalMinutes < $1.totalMinutes })
        guard let sleepSession else { return SleepSnapshotValues() }
        let summary = SleepService.summary(for: sleepSession, context: context)
        let rem = summary.blocks.filter { $0.stage == .rem }.reduce(0) { $0 + $1.durationMinutes }
        return SleepSnapshotValues(
            totalMinutes: sleepSession.totalMinutes,
            score: SleepScore.calculate(summary).score,
            deep: summary.deepMinutes,
            light: summary.lightMinutes,
            rem: rem,
            awake: summary.awakeMinutes
        )
    }

    private static func collectWorkoutState(
        context: ModelContext,
        liveWorkout: LiveWorkoutManager?
    ) -> WorkoutSnapshotValues {
        let activeDesc = FetchDescriptor<ActivitySession>(sortBy: [SortDescriptor(\.startedAt, order: .reverse)])
        let activeSession = ((try? context.fetch(activeDesc)) ?? [])
            .first(where: { $0.status == .recording || $0.status == .paused })
        let liveStats = liveWorkout?.stats
        let workoutActive = activeSession != nil || liveStats != nil
        let workoutType = activeSession?.type.replacingOccurrences(of: "_", with: " ").capitalized
        let duration = activeSession.map { max(0, Int(Date().timeIntervalSince($0.startedAt))) }
        return WorkoutSnapshotValues(
            active: workoutActive,
            type: workoutType,
            durationSeconds: duration,
            liveHeartRate: liveStats?.lastHR?.value,
            liveSpo2: liveStats?.lastSpO2?.value
        )
    }
}
