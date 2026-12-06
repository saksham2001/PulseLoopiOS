import Foundation

/// A prompt to extend the day's primary sleep session forward to the end of a bedtime window
/// when the ring closed sleep early while zero steps were logged in the gap (Android PR #149 / #154).
struct SleepTailSuggestion: Equatable {
    let sessionId: UUID
    let sessionDate: Date
    let ringEndedAt: Date
    let bedtimeEndedAt: Date
    let suggestedEndAt: Date
    let gapMinutes: Int
}

struct BedtimeWindow: Equatable {
    let start: Date
    let end: Date
}

enum SleepTailSuggestionDetector {
    static let minGapMinutes = 15
    static let maxGapMinutes = SleepRecordExtension.maxOutwardExtensionMinutes
    private static let minuteSeconds: TimeInterval = 60

    static func detect(
        daySessions: [SleepSession],
        bedtimeWindows: [BedtimeWindow],
        stepBuckets: [ActivityBucketSample],
        isDismissed: (UUID) -> Bool,
        isEdited: (SleepSession) -> Bool = { $0.isManuallyEdited },
        calendar: Calendar = .current
    ) -> SleepTailSuggestion? {
        guard !bedtimeWindows.isEmpty, !daySessions.isEmpty else { return nil }

        // Prefer the longest/primary session on days that also hold a short afternoon nap.
        let candidates = daySessions.sorted {
            if $0.totalMinutes != $1.totalMinutes { return $0.totalMinutes > $1.totalMinutes }
            return $0.endAt > $1.endAt
        }

        for session in candidates {
            // Do not second-guess a record the user already edited (Android PR #154 manual-edit cap).
            if isEdited(session) { continue }
            if isDismissed(session.id) { continue }

            let matchingWindows = bedtimeWindows.filter { window in
                window.start <= session.endAt && window.end > session.endAt
            }
            guard let window = matchingWindows.max(by: { $0.end < $1.end }) else { continue }

            let rawGapMinutes = Int(window.end.timeIntervalSince(session.endAt) / minuteSeconds)
            guard rawGapMinutes >= minGapMinutes else { continue }

            let cappedGapMinutes = min(rawGapMinutes, maxGapMinutes)
            let suggestedEndAt = session.endAt.addingTimeInterval(Double(cappedGapMinutes) * minuteSeconds)

            // Reject if any step bucket inside (session.endAt, suggestedEndAt) logged steps.
            let hasStepsInGap = stepBuckets.contains { bucket in
                guard bucket.steps > 0 else { return false }
                let durationSec = Double(bucket.durationMinutes ?? 15) * minuteSeconds
                let bucketEnd = bucket.timestamp.addingTimeInterval(durationSec)
                return bucketEnd > session.endAt && bucket.timestamp < suggestedEndAt
            }
            if hasStepsInGap { continue }

            // Never extend across another recorded session of the same day.
            let overlapsOther = daySessions.contains { other in
                other.id != session.id && other.endAt > session.endAt && other.startAt < suggestedEndAt
            }
            if overlapsOther { continue }

            return SleepTailSuggestion(
                sessionId: session.id,
                sessionDate: session.date,
                ringEndedAt: session.endAt,
                bedtimeEndedAt: window.end,
                suggestedEndAt: suggestedEndAt,
                gapMinutes: cappedGapMinutes
            )
        }
        return nil
    }
}

/// Per-session dismissal persistence for `SleepTailSuggestion`.
enum SleepTailSuggestionStore {
    private static let key = "sleepTailSuggestion.dismissedIds"
    private static let maxStoredIds = 128

    static func isDismissed(sessionId: UUID, defaults: UserDefaults = .standard) -> Bool {
        let ids = defaults.stringArray(forKey: key) ?? []
        return ids.contains(sessionId.uuidString)
    }

    static func dismiss(sessionId: UUID, defaults: UserDefaults = .standard) {
        var ids = defaults.stringArray(forKey: key) ?? []
        let target = sessionId.uuidString
        if !ids.contains(target) {
            ids.append(target)
            if ids.count > maxStoredIds {
                ids.removeFirst(ids.count - maxStoredIds)
            }
            defaults.set(ids, forKey: key)
        }
    }
}
