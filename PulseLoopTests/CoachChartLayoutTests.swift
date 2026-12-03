import Foundation
import XCTest
@testable import PulseLoop

@MainActor
final class CoachChartLayoutTests: XCTestCase {
    func testDailyChartPreservesTimeAndBreaksAtMissingDates() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let readings = [
            CoachChartPoint(x: "2026-11-04", y: 4, series: nil),
            CoachChartPoint(x: "2026-11-01", y: 1, series: nil),
            CoachChartPoint(x: "2026-11-02", y: 2, series: nil),
        ]

        let points = CoachChartView.plotPoints(readings, calendar: calendar)

        XCTAssertEqual(points.map(\.y), [1, 2, 4])
        XCTAssertEqual(points.map(\.x), [0, 86_400, 259_200])
        XCTAssertEqual(points.map(\.segment), [0, 0, 1])
    }

    func testHourlyChartBreaksAtMissingHours() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let readings = ["07:00", "08:00", "11:00"].map {
            CoachChartPoint(x: "2026-11-12 \($0)", y: 72, series: nil)
        }

        let points = CoachChartView.plotPoints(readings, calendar: calendar)

        XCTAssertEqual(points.map(\.x), [0, 3600, 14_400])
        XCTAssertEqual(points.map(\.segment), [0, 0, 1])
    }
}
