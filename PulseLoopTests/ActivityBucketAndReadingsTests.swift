import Foundation
import XCTest
@testable import PulseLoop

final class ActivityBucketAndReadingsTests: XCTestCase {

    func testBucketRangeFormatsStartAndEndWhenDurationSet() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let locale = Locale(identifier: "en_US")
        let withDuration = ReadingsTimeFormatter.bucketRange(timestamp: start, durationMinutes: 15, locale: locale)
        XCTAssertTrue(withDuration.contains("–"), "Expected time range separator in \(withDuration)")

        let withoutDuration = ReadingsTimeFormatter.bucketRange(timestamp: start, durationMinutes: nil, locale: locale)
        XCTAssertFalse(withoutDuration.contains("–"), "Expected single start time in \(withoutDuration)")
    }

    func testSubMinuteReadingsIncludeSeconds() {
        let t1 = Date(timeIntervalSince1970: 1_700_000_010)
        let t2 = Date(timeIntervalSince1970: 1_700_000_025)
        XCTAssertTrue(ReadingsTimeFormatter.hasSubMinuteReadings([t1, t2]))

        let hourly1 = Date(timeIntervalSince1970: 1_700_000_000)
        let hourly2 = Date(timeIntervalSince1970: 1_700_003_600)
        XCTAssertFalse(ReadingsTimeFormatter.hasSubMinuteReadings([hourly1, hourly2]))

        let locale = Locale(identifier: "en_US_POSIX")
        let withSeconds = ReadingsTimeFormatter.readingTimestamp(t1, showSeconds: true, locale: locale)
        let withoutSeconds = ReadingsTimeFormatter.readingTimestamp(t1, showSeconds: false, locale: locale)
        XCTAssertTrue(withSeconds.count > withoutSeconds.count)
    }
}
