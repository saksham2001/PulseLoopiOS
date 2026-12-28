import Foundation
import SwiftData

/// A history transaction's activity snapshot. Reads throw; mutations never save internally.
/// The caller commits all buckets and derived daily totals together before consuming ring history.
/// RWfit commits one page per transaction: buckets upsert by start epoch and day totals are
/// re-derived from every stored bucket of that day, so a day split across pages sums once.
@MainActor
final class RWfitActivityPersistence {
    nonisolated deinit {}
    private let context: ModelContext
    private var days: [Date: ActivityDaily] = [:]
    private var bucketsByEpoch: [Int: ActivityBucketSample] = [:]
    /// Keyed by the bucket's stored `date`, which is what a day's total sums over.
    private var bucketsByDay: [Date: [ActivityBucketSample]] = [:]
    private(set) var touchedDays: Set<Date> = []

    /// Loads only what `events` can touch: the day rows they fall on, every bucket already stored for
    /// those days (a day total sums them all), and any bucket they replace.
    init(context: ModelContext, events: [PulseEvent]) throws {
        self.context = context
        var dates: Set<Date> = []
        var epochs: Set<Int> = []
        for event in events {
            switch event {
            case let .activityUpdate(timestamp, _, _, _):
                dates.insert(Calendar.current.startOfDay(for: timestamp))
            case let .activityBucket(timestamp, _, _):
                dates.insert(Calendar.current.startOfDay(for: timestamp))
                epochs.insert(Int(timestamp.timeIntervalSince1970))
            default:
                break
            }
        }
        guard !dates.isEmpty else { return }
        let touchedDates = Array(dates)
        let touchedEpochs = Array(epochs)
        let storedDays = try context.fetch(FetchDescriptor<ActivityDaily>(predicate: #Predicate {
            touchedDates.contains($0.date)
        }))
        // `date` is not unique; keep using the first row stored for a day.
        for row in storedDays where days[row.date] == nil { days[row.date] = row }
        // A replaced bucket is matched by epoch as well, because one stored in another time zone
        // carries that zone's midnight as its `date`.
        let storedBuckets = try context.fetch(FetchDescriptor<ActivityBucketSample>(predicate: #Predicate {
            touchedDates.contains($0.date) || touchedEpochs.contains($0.startEpoch)
        }))
        for bucket in storedBuckets { index(bucket) }
    }

    func apply(_ event: PulseEvent) -> Bool {
        switch event {
        case let .activityUpdate(timestamp, steps, distanceMeters, calories):
            let row = day(timestamp)
            row.steps = max(row.steps, steps)
            row.distanceMeters = max(row.distanceMeters, distanceMeters)
            row.calories = max(row.calories, calories)
            row.source = "live"
            recordChange(row)
            return true
        case let .activityBucket(timestamp, steps, distanceMeters):
            let epoch = Int(timestamp.timeIntervalSince1970)
            if let bucket = bucketsByEpoch[epoch] {
                bucket.steps = steps
                bucket.distanceMeters = distanceMeters
                bucket.updatedAt = Date()
            } else {
                let bucket = ActivityBucketSample(timestamp: timestamp, steps: steps, distanceMeters: distanceMeters)
                context.insert(bucket)
                index(bucket)
            }
            let row = day(timestamp)
            let dayBuckets = bucketsByDay[row.date] ?? []
            let totalSteps = dayBuckets.reduce(0) { $0 + $1.steps }
            let totalDistance = dayBuckets.reduce(0.0) { $0 + $1.distanceMeters }
            // Today's cumulative reading can lead the ring's most recent logged bucket.
            if Calendar.current.isDateInToday(row.date), row.steps > totalSteps || row.distanceMeters > totalDistance {
                row.steps = max(row.steps, totalSteps)
                row.distanceMeters = max(row.distanceMeters, totalDistance)
            } else {
                row.steps = totalSteps
                row.distanceMeters = totalDistance
                row.source = ActivityService.ringHistorySource
            }
            recordChange(row)
            return true
        default:
            return false
        }
    }

    private func day(_ timestamp: Date) -> ActivityDaily {
        let date = Calendar.current.startOfDay(for: timestamp)
        if let row = days[date] { return row }
        let row = ActivityDaily(date: date, source: ActivityService.ringHistorySource)
        context.insert(row)
        days[date] = row
        return row
    }

    private func index(_ bucket: ActivityBucketSample) {
        if bucketsByEpoch[bucket.startEpoch] == nil { bucketsByEpoch[bucket.startEpoch] = bucket }
        bucketsByDay[bucket.date, default: []].append(bucket)
    }

    private func recordChange(_ row: ActivityDaily) {
        row.syncedAt = Date()
        row.updatedAt = Date()
        touchedDays.insert(row.date)
    }
}
