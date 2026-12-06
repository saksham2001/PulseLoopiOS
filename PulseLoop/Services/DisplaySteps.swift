import Foundation

/// Single source of truth for resolving displayed steps & distance from an `ActivityDaily`
/// row and the user's `StepSource` preference (Android PR #98).
/// Exporters / archives must continue reading `row.steps` directly.
enum DisplaySteps {
    static func count(for row: ActivityDaily?, source: StepSource) -> Int? {
        guard let row else { return nil }
        switch source {
        case .ring:
            return row.steps
        case .phone:
            return row.phoneSteps ?? row.steps
        case .auto:
            return max(row.steps, row.phoneSteps ?? 0)
        }
    }

    static func distanceMeters(for row: ActivityDaily?, source: StepSource) -> Double? {
        guard let row else { return nil }
        switch source {
        case .ring:
            return row.distanceMeters
        case .phone:
            return row.phoneDistanceMeters ?? row.distanceMeters
        case .auto:
            if let phoneSteps = row.phoneSteps, phoneSteps > row.steps, let phoneDist = row.phoneDistanceMeters {
                return phoneDist
            }
            return row.distanceMeters
        }
    }
}
