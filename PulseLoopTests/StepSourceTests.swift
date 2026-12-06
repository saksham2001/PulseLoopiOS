import Foundation
import XCTest
@testable import PulseLoop

final class StepSourceTests: XCTestCase {

    func testDisplayStepsRespectsRingPhoneAndAuto() {
        let row = ActivityDaily(date: Date(), steps: 4_200, calories: 180, distanceMeters: 3_100)
        row.phoneSteps = 6_800
        row.phoneDistanceMeters = 5_000

        XCTAssertEqual(DisplaySteps.count(for: row, source: .ring), 4_200)
        XCTAssertEqual(DisplaySteps.distanceMeters(for: row, source: .ring), 3_100)

        XCTAssertEqual(DisplaySteps.count(for: row, source: .phone), 6_800)
        XCTAssertEqual(DisplaySteps.distanceMeters(for: row, source: .phone), 5_000)

        XCTAssertEqual(DisplaySteps.count(for: row, source: .auto), 6_800)
        XCTAssertEqual(DisplaySteps.distanceMeters(for: row, source: .auto), 5_000)
    }

    func testPhoneModeFallsBackToRingWhenPhoneStepsNil() {
        let row = ActivityDaily(date: Date(), steps: 3_500, calories: 140, distanceMeters: 2_600)
        XCTAssertNil(row.phoneSteps)
        XCTAssertEqual(DisplaySteps.count(for: row, source: .phone), 3_500)
        XCTAssertEqual(DisplaySteps.distanceMeters(for: row, source: .phone), 2_600)
    }
}
