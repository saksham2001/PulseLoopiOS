import CoreMotion
import Foundation
import SwiftData

/// Reads step count and distance from CoreMotion's `CMPedometer` and stores them on
/// `ActivityDaily.phoneSteps` / `phoneDistanceMeters` without overwriting ring data.
@MainActor
enum PhoneStepManager {
    private static let pedometer = CMPedometer()

    static var isAvailable: Bool {
        CMPedometer.isStepCountingAvailable()
    }

    static func refreshToday(context: ModelContext, now: Date = Date()) async {
        guard isAvailable else { return }
        let start = Calendar.current.startOfDay(for: now)
        guard start < now else { return }

        let data: CMPedometerData? = await withCheckedContinuation { continuation in
            pedometer.queryPedometerData(from: start, to: now) { pedometerData, _ in
                continuation.resume(returning: pedometerData)
            }
        }
        guard let data else { return }

        let steps = data.numberOfSteps.intValue
        let distance = data.distance?.doubleValue

        let row: ActivityDaily
        let isNew: Bool
        if let existing = MetricsRepository.activity(on: start, context: context) {
            row = existing
            isNew = false
        } else {
            row = ActivityDaily(date: start, source: "phone")
            context.insert(row)
            isNew = true
        }
        let newPhoneSteps = max(row.phoneSteps ?? 0, steps)
        let newPhoneDistance = distance.map { max(row.phoneDistanceMeters ?? 0, $0) } ?? row.phoneDistanceMeters
        guard isNew || newPhoneSteps != row.phoneSteps || newPhoneDistance != row.phoneDistanceMeters else {
            return
        }
        row.phoneSteps = newPhoneSteps
        row.phoneDistanceMeters = newPhoneDistance
        row.updatedAt = Date()
        try? context.save()
        PulseDataChange.shared.notify()
    }
}
