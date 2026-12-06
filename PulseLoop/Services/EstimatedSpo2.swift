import Foundation
import SwiftData

/// Detects hourly SpO₂ readings that a ring computed from heart rate rather than measuring with an
/// optical oximeter (Android PR #129).
enum EstimatedSpo2 {
    static let pairWindowSeconds: TimeInterval = 2 * 60
    static let minPairs = 24
    static let minRepeats = 12
    static let lookbackSeconds: TimeInterval = 7 * 86_400
    private static let historySource = "history"

    struct Sample: Equatable {
        let timestamp: Date
        let value: Double
    }

    static func hourly(spo2: [Sample], respiratoryTimestamps: Set<TimeInterval>) -> [Sample] {
        spo2.filter { respiratoryTimestamps.contains($0.timestamp.timeIntervalSince1970) }
    }

    static func pairs(hourly: [Sample], heartRate: [Sample]) -> [(hr: Int, spo2: Int)] {
        guard !hourly.isEmpty, !heartRate.isEmpty else { return [] }
        let sortedHR = heartRate.sorted { $0.timestamp < $1.timestamp }
        var result: [(hr: Int, spo2: Int)] = []

        for s in hourly {
            let target = s.timestamp
            // Binary search for nearest HR sample within pairWindowSeconds.
            var lo = 0
            var hi = sortedHR.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if sortedHR[mid].timestamp < target {
                    lo = mid + 1
                } else {
                    hi = mid
                }
            }
            var best: Sample?
            var bestDist = TimeInterval.greatestFiniteMagnitude
            for idx in [lo - 1, lo] where idx >= 0 && idx < sortedHR.count {
                let candidate = sortedHR[idx]
                let dist = abs(candidate.timestamp.timeIntervalSince(target))
                if dist < bestDist {
                    bestDist = dist
                    best = candidate
                }
            }
            if let best, bestDist <= pairWindowSeconds {
                result.append((hr: Int(best.value), spo2: Int(s.value)))
            }
        }
        return result
    }

    static func derivesFromHeartRate(_ pairs: [(hr: Int, spo2: Int)]) -> Bool {
        guard pairs.count >= minPairs else { return false }
        var byHR: [Int: Set<Int>] = [:]
        var distinctSpo2: Set<Int> = []
        for (hr, spo2) in pairs {
            byHR[hr, default: []].insert(spo2)
            distinctSpo2.insert(spo2)
        }
        guard pairs.count - byHR.count >= minRepeats else { return false }
        guard distinctSpo2.count >= 2 else { return false }
        return byHR.values.allSatisfy { $0.count == 1 }
    }

    static func estimated(
        spo2: [Sample],
        respiratoryTimestamps: Set<TimeInterval>,
        evidence: [Sample],
        evidenceRespiratoryTimestamps: Set<TimeInterval>,
        evidenceHeartRate: [Sample]
    ) -> Set<TimeInterval> {
        let evidencePairs = pairs(
            hourly: hourly(spo2: evidence, respiratoryTimestamps: evidenceRespiratoryTimestamps),
            heartRate: evidenceHeartRate
        )
        guard derivesFromHeartRate(evidencePairs) else { return [] }
        return Set(hourly(spo2: spo2, respiratoryTimestamps: respiratoryTimestamps).map { $0.timestamp.timeIntervalSince1970 })
    }

    @MainActor
    static func estimatedTimestamps(
        context: ModelContext,
        from: Date,
        to: Date,
        now: Date = Date()
    ) -> Set<TimeInterval> {
        let spo2 = MetricsRepository.measurements(kind: .spo2, start: from, end: to, context: context)
            .filter { $0.sourceRaw == historySource }
            .map { Sample(timestamp: $0.timestamp, value: $0.value) }
        guard !spo2.isEmpty else { return [] }

        let since = now.addingTimeInterval(-lookbackSeconds)
        let evidence = MetricsRepository.measurements(kind: .spo2, start: since, end: now, context: context)
            .filter { $0.sourceRaw == historySource }
            .map { Sample(timestamp: $0.timestamp, value: $0.value) }

        let respStart = min(from, since)
        let respRows = MetricsRepository.measurements(kind: .respiratoryRate, start: respStart, end: now, context: context)
            .filter { $0.sourceRaw == historySource }
        let respiratory = Set(respRows.map { $0.timestamp.timeIntervalSince1970 })

        let hrRows = MetricsRepository.measurements(
            kind: .heartRate,
            start: since.addingTimeInterval(-pairWindowSeconds),
            end: now.addingTimeInterval(pairWindowSeconds),
            context: context
        ).filter { $0.sourceRaw == historySource }
        let heartRate = hrRows.map { Sample(timestamp: $0.timestamp, value: $0.value) }

        return estimated(
            spo2: spo2,
            respiratoryTimestamps: respiratory,
            evidence: evidence,
            evidenceRespiratoryTimestamps: respiratory,
            evidenceHeartRate: heartRate
        )
    }
}
