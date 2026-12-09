import Foundation
import SwiftData

/// Drives automatic MQTT publishes off `PulseDataChange.shared.token` and `scenePhase` edges.
/// Mirrors `StravaSyncPublisher` / `HealthSyncPublisher` and is retained for app lifetime by `PulseLoopApp`.
@MainActor
final class MqttSyncPublisher {
    nonisolated deinit {}

    private let modelContext: ModelContext
    private let liveWorkout: LiveWorkoutManager
    private var debounceTask: Task<Void, Never>?
    private var activePublishTask: Task<Void, Never>?
    private var pendingFollowUpIsLive: Bool?

    /// Coalesce rapid live/history bursts (~5 s cadence, matching Android `MqttLivePublisher`).
    private static let liveDebounceSeconds: Double = 5

    init(context: ModelContext, liveWorkout: LiveWorkoutManager) {
        self.modelContext = context
        self.liveWorkout = liveWorkout
    }

    func start() {
        observeDataChange()
    }

    func kick() {
        let prefs = MqttPrefsStore.shared.prefs
        guard prefs.isConfigured else { return }
        if prefs.liveStreamingEnabled {
            schedulePublish(isLive: true, delaySeconds: Self.liveDebounceSeconds)
        } else if isPeriodicPublishDue(prefs: prefs) {
            schedulePublish(isLive: false, delaySeconds: 1)
        }
    }

    static func resetPool() {
        Task {
            await MqttSessionPool.shared.close()
        }
    }

    private func observeDataChange() {
        withObservationTracking {
            _ = PulseDataChange.shared.token
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observeDataChange()
                self.onDataChanged()
            }
        }
    }

    private func onDataChanged() {
        let prefs = MqttPrefsStore.shared.prefs
        guard prefs.isConfigured else { return }
        if prefs.liveStreamingEnabled {
            schedulePublish(isLive: true, delaySeconds: Self.liveDebounceSeconds)
        } else if isPeriodicPublishDue(prefs: prefs) {
            schedulePublish(isLive: false, delaySeconds: Self.liveDebounceSeconds)
        }
    }

    private func isPeriodicPublishDue(prefs: MqttPrefs) -> Bool {
        guard let last = prefs.lastPublishAt else { return true }
        let interval = TimeInterval(prefs.effectiveSyncIntervalMinutes * 60)
        return Date().timeIntervalSince(last) >= interval
    }

    private func schedulePublish(isLive: Bool, delaySeconds: Double) {
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard !Task.isCancelled else { return }
            self?.triggerOrQueuePublish(isLive: isLive)
        }
    }

    private func triggerOrQueuePublish(isLive: Bool) {
        guard MqttPrefsStore.shared.prefs.isConfigured else { return }
        if activePublishTask != nil {
            pendingFollowUpIsLive = isLive
            return
        }
        activePublishTask = Task { [weak self] in
            guard let self else { return }
            _ = await MqttExporter.run(
                context: self.modelContext,
                liveWorkout: self.liveWorkout,
                isLive: isLive
            )
            self.activePublishTask = nil
            if let followUp = self.pendingFollowUpIsLive {
                self.pendingFollowUpIsLive = nil
                self.schedulePublish(isLive: followUp, delaySeconds: Self.liveDebounceSeconds)
            }
        }
    }
}
