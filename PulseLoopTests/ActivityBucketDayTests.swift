import XCTest
import SwiftData
@testable import PulseLoop

/// Which rows make up "one day" for step buckets and daily activity: unsaved rows, clock changes, time
/// zone changes, duplicates and interrupted syncs. The lookups are bounded by date, so each case here is
/// one a wrong bound would get wrong.
@MainActor
final class ActivityBucketDayTests: XCTestCase {
    private let homeTimeZone = NSTimeZone.default

    override func tearDown() {
        NSTimeZone.default = homeTimeZone
        super.tearDown()
    }

    private func use(_ zone: String) throws {
        NSTimeZone.default = try XCTUnwrap(TimeZone(identifier: zone))
        XCTAssertEqual(Calendar.current.timeZone.identifier, zone, "precondition: the app's calendar follows")
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) throws -> Date {
        try XCTUnwrap(Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)))
    }

    private func insertDaily(at instant: Date, steps: Int, into context: ModelContext) {
        let row = ActivityDaily(date: instant, steps: steps)
        row.date = instant   // init snaps to midnight; a restored archive keeps the stored instant
        context.insert(row)
    }

    private func apply(_ timestamp: Date, _ steps: Int, _ distance: Double = 0, _ context: ModelContext) {
        ActivityService.applyActivityBucket(date: timestamp, steps: steps, distanceMeters: distance, context: context)
    }

    private func total(_ day: Date, _ context: ModelContext) -> Int? {
        MetricsRepository.activity(on: day, context: context)?.steps
    }

    // MARK: activity(on:)

    func testActivityOnMatchesAnyInstantOfTheDayAndNothingOutsideIt() throws {
        let context = try TestSupport.makeContext()
        let day = TestSupport.day(-3), next = TestSupport.day(-2)
        insertDaily(at: day.addingTimeInterval(-1), steps: 1, into: context)
        insertDaily(at: next, steps: 3, into: context)
        try context.save()
        XCTAssertNil(MetricsRepository.activity(on: day, context: context))

        insertDaily(at: next.addingTimeInterval(-1), steps: 2, into: context)
        XCTAssertEqual(total(day, context), 2, "an unsaved row at 23:59:59 is this day's")
        try context.save()
        XCTAssertEqual(total(day.addingTimeInterval(15 * 3600), context), 2)
    }

    func testActivityOnReturnsTheEarliestOfSeveralRows() throws {
        let context = try TestSupport.makeContext()
        let day = TestSupport.day(-3)
        for (hour, steps) in [(9, 9), (2, 2), (20, 20)] {
            insertDaily(at: day.addingTimeInterval(Double(hour) * 3600), steps: steps, into: context)
            try context.save()
        }
        XCTAssertEqual(total(day, context), 2)
        insertDaily(at: day, steps: 1, into: context)
        XCTAssertEqual(total(day, context), 1, "an unsaved earlier row sorts ahead of stored ones")
    }

    /// A day restored twice has two rows with the same date. Every bucket must land on the same one.
    func testBucketsStayOnTheFirstOfTwoRowsWithTheSameDate() throws {
        let context = try TestSupport.makeContext()
        let day = TestSupport.day(-3)
        for minutes in 1...2 {
            insertDaily(at: day, steps: -minutes, into: context)
            try context.save()
        }
        for index in 0..<12 {
            let timestamp = day.addingTimeInterval(Double(index) * 900)
            ActivityService.applyActivityBucket(date: timestamp, steps: 10, distanceMeters: 5, context: context)
        }
        XCTAssertEqual(MetricsRepository.activityRows(context: context).map(\.steps).sorted(), [-2, 120])
    }

    /// Cairo skips midnight on 24 April 2026, so that day starts at 01:00: "start plus one day" would
    /// reach an hour into the 25th and return the wrong row.
    func testActivityOnWhenTheDayHasNoMidnight() throws {
        try use("Africa/Cairo")
        let context = try TestSupport.makeContext()
        insertDaily(at: try date(2026, 4, 25), steps: 25, into: context)
        try context.save()
        XCTAssertNil(MetricsRepository.activity(on: try date(2026, 4, 24, 12), context: context))
        XCTAssertEqual(total(try date(2026, 4, 25, 12), context), 25)
    }

    // MARK: Day totals

    func testClockChangeDaysSumTheirOwnBucketsOnly() throws {
        try use("America/New_York")
        for (month, day, count) in [(3, 8, 92), (11, 1, 100)] {   // 23 h and 25 h
            let context = try TestSupport.makeContext()
            let start = try date(2026, month, day)
            for index in -4..<(count + 4) { apply(start.addingTimeInterval(Double(index) * 900), 10, 5, context) }
            XCTAssertEqual(total(start, context), count * 10)
            XCTAssertEqual(MetricsRepository.activity(on: start, context: context)?.distanceMeters, Double(count) * 5)
            XCTAssertEqual(total(start.addingTimeInterval(-900), context), 40)
            XCTAssertEqual(total(start.addingTimeInterval(Double(count) * 900), context), 40)
        }
    }

    /// A bucket belongs to the day it was stored under, even after the user changes time zone.
    func testBucketsKeepTheirStoredDayAfterATimeZoneChange() throws {
        try use("America/New_York")
        let context = try TestSupport.makeContext()
        let evening = try date(2026, 6, 10, 22)   // 04:00 on the 11th in Paris
        apply(evening, 100, 0, context)

        try use("Europe/Paris")
        apply(evening.addingTimeInterval(900), 7, 0, context)
        XCTAssertEqual(total(try date(2026, 6, 11, 12), context), 7, "the New York bucket is not in the Paris day")

        // Re-sent from the new zone: the bucket's value changes, its day does not.
        apply(evening, 150, 0, context)
        XCTAssertEqual(total(try date(2026, 6, 11, 12), context), 7)
        let epoch = Int(evening.timeIntervalSince1970)
        let stored = try context.fetch(FetchDescriptor<ActivityBucketSample>(predicate: #Predicate { $0.startEpoch == epoch }))
        XCTAssertEqual(stored.map(\.steps), [150])
    }

    /// Both zones start 1 November at the same instant, but only New York's day has a 25th hour.
    func testTwentyFifthHourStillCountsInAZoneWithoutTheClockChange() throws {
        try use("America/New_York")
        let context = try TestSupport.makeContext()
        let start = try date(2026, 11, 1)
        apply(start.addingTimeInterval(24.5 * 3600), 100, 0, context)

        try use("America/Santo_Domingo")
        XCTAssertEqual(try date(2026, 11, 1), start, "precondition")
        apply(start, 1, 0, context)
        XCTAssertEqual(total(start, context), 101)
    }

    func testRevisedAndOutOfOrderBucketsReplaceRatherThanAdd() throws {
        let context = try TestSupport.makeContext()
        let day = TestSupport.day(-2)
        for index in [5, 0, 3, 5, 1, 0] { apply(day.addingTimeInterval(Double(index) * 900), index + 1, 1, context) }
        XCTAssertEqual(total(day, context), 6 + 1 + 4 + 2)
        apply(day.addingTimeInterval(5 * 900), 2, 1, context)
        XCTAssertEqual(total(day, context), 2 + 1 + 4 + 2, "a past day follows its buckets down as well as up")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ActivityBucketSample>()), 4)
    }

    func testStepsOnlyBucketsKeepTheStoredDistance() throws {
        let context = try TestSupport.makeContext()
        let day = TestSupport.day(-1)
        TestSupport.insertActivity(date: day, steps: 900, distanceMeters: 4000, source: "live", into: context)
        let synced = Date(timeIntervalSince1970: 1_700_000_000)
        ActivityService.applyActivityBucket(date: day, steps: 500, distanceMeters: 0, syncedAt: synced, context: context)
        let row = try XCTUnwrap(MetricsRepository.activity(on: day, context: context))
        XCTAssertEqual(row.steps, 500)
        XCTAssertEqual(row.distanceMeters, 4000)
        XCTAssertEqual(row.source, ActivityService.ringHistorySource)
        XCTAssertEqual(row.syncedAt, synced)
    }

    // MARK: Unsaved rows and interrupted syncs

    func testUnsavedBucketsCountTowardTheTotalAndTheCalorieEstimate() throws {
        let context = try TestSupport.makeContext()
        let day = TestSupport.day(-1)
        context.insert(ActivityBucketSample(timestamp: day.addingTimeInterval(8 * 3600), steps: 1500, distanceMeters: 900))
        apply(day.addingTimeInterval(9 * 3600), 1200, 800, context)
        XCTAssertEqual(total(day, context), 2700)

        let row = try XCTUnwrap(MetricsRepository.activity(on: day, context: context))
        DailyCalorieEstimator.recompute(day: day, context: context)
        let beforeSave = try XCTUnwrap(row.estimatedActiveCalories)
        try context.save()
        DailyCalorieEstimator.recompute(day: day, context: context)
        XCTAssertEqual(row.estimatedActiveCalories, beforeSave)
    }

    /// The process dies with half a day applied; the next sync sends the whole day.
    func testDayCutOffHalfwayThenSentAgainSumsOnce() throws {
        let container = try ModelContainerFactory.make(inMemory: true)
        let day = TestSupport.day(-1)
        func send(_ count: Int, to subscriber: EventPersistenceSubscriber) {
            for index in 0..<count {
                subscriber.persist(.activityBucket(timestamp: day.addingTimeInterval(Double(index) * 900), steps: 10, distanceMeters: 5))
            }
        }
        send(48, to: EventPersistenceSubscriber(context: ModelContext(container)))

        let context = ModelContext(container)
        let subscriber = EventPersistenceSubscriber(context: context)
        send(96, to: subscriber)
        subscriber.flush()
        let other = ModelContext(container)
        XCTAssertEqual(total(day, other), 960)
        XCTAssertEqual(try other.fetchCount(FetchDescriptor<ActivityBucketSample>()), 96)
    }

    /// Ring history is erased on the strength of this barrier alone.
    func testBarrierPutsBucketsAndTheirTotalOnDisk() throws {
        let container = try ModelContainerFactory.make(inMemory: true)
        let day = TestSupport.day(-1)
        let subscriber = EventPersistenceSubscriber(context: ModelContext(container))
        for index in 0..<30 {
            subscriber.persist(.activityBucket(timestamp: day.addingTimeInterval(Double(index) * 900), steps: 10, distanceMeters: 5))
        }
        var outcome: Bool?
        subscriber.persist(.historyCommitBarrier(RingHistoryCommit.register { outcome = $0 }))
        XCTAssertEqual(outcome, true)
        let other = ModelContext(container)
        XCTAssertEqual(try other.fetchCount(FetchDescriptor<ActivityBucketSample>()), 30)
        XCTAssertEqual(total(day, other), 300)
    }
}
