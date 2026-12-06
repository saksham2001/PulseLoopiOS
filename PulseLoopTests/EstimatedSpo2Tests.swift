import Foundation
import XCTest
@testable import PulseLoop

final class EstimatedSpo2Tests: XCTestCase {

    func testDetectsFixedHeartRateToSpo2Mapping() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        var spo2: [EstimatedSpo2.Sample] = []
        var hr: [EstimatedSpo2.Sample] = []
        var respTimestamps: Set<TimeInterval> = []

        // 24 hourly samples where HR 55 -> 95% and HR 75 -> 98% deterministically.
        for i in 0..<24 {
            let ts = base.addingTimeInterval(Double(i) * 3600)
            let isLow = i % 2 == 0
            spo2.append(EstimatedSpo2.Sample(timestamp: ts, value: isLow ? 95 : 98))
            hr.append(EstimatedSpo2.Sample(timestamp: ts.addingTimeInterval(-20), value: isLow ? 55 : 75))
            respTimestamps.insert(ts.timeIntervalSince1970)
        }

        let estimated = EstimatedSpo2.estimated(
            spo2: spo2,
            respiratoryTimestamps: respTimestamps,
            evidence: spo2,
            evidenceRespiratoryTimestamps: respTimestamps,
            evidenceHeartRate: hr
        )
        XCTAssertEqual(estimated.count, 24)
    }

    func testDisagreeingSpo2AtSameHeartRateIsNotEstimated() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        var spo2: [EstimatedSpo2.Sample] = []
        var hr: [EstimatedSpo2.Sample] = []
        var respTimestamps: Set<TimeInterval> = []

        for i in 0..<24 {
            let ts = base.addingTimeInterval(Double(i) * 3600)
            // Same HR 65 maps to 96, 97, 98 across readings -> real oximeter.
            spo2.append(EstimatedSpo2.Sample(timestamp: ts, value: Double(96 + (i % 3))))
            hr.append(EstimatedSpo2.Sample(timestamp: ts, value: 65))
            respTimestamps.insert(ts.timeIntervalSince1970)
        }

        let estimated = EstimatedSpo2.estimated(
            spo2: spo2,
            respiratoryTimestamps: respTimestamps,
            evidence: spo2,
            evidenceRespiratoryTimestamps: respTimestamps,
            evidenceHeartRate: hr
        )
        XCTAssertTrue(estimated.isEmpty)
    }
}
