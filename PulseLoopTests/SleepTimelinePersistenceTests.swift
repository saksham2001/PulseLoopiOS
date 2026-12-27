import XCTest
import SwiftData
@testable import PulseLoop

/// The ring sends a night as many short packets, and they arrive faster than the batched save. Each
/// packet must therefore see the rows earlier packets inserted, moved or deleted but have not saved.
@MainActor
final class SleepTimelinePersistenceTests: XCTestCase {
    private let originalZone = NSTimeZone.default

    override func setUp() {
        super.setUp()
        NSTimeZone.default = zone("America/New_York")
    }

    override func tearDown() {
        NSTimeZone.default = originalZone
        super.tearDown()
    }

    private func zone(_ identifier: String) -> TimeZone { TimeZone(identifier: identifier)! }

    private func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    /// `count` packets of 15 minutes each, back to back from `start`.
    private func packets(from start: Date, count: Int) -> [PulseEvent] {
        (0..<count).map { index in
            .sleepTimeline(timestamp: start.addingTimeInterval(Double(index) * 900.0),
                           stages: Array(repeating: index % 2 == 0 ? .light : .deep, count: 15))
        }
    }

    private func sessions(_ context: ModelContext) throws -> [SleepSession] {
        try context.fetch(FetchDescriptor<SleepSession>()).sorted { $0.startAt < $1.startAt }
    }

    private func blocks(of session: SleepSession, _ context: ModelContext) throws -> [SleepStageBlock] {
        try context.fetch(FetchDescriptor<SleepStageBlock>())
            .filter { $0.sessionId == session.id }
            .sorted { $0.startAt < $1.startAt }
    }

    private func assertWholeNight(_ context: ModelContext, from start: Date, packets count: Int, _ message: String) throws {
        let rows = try sessions(context)
        XCTAssertEqual(rows.count, 1, message)
        let row = try XCTUnwrap(rows.first, message)
        XCTAssertEqual(row.startAt, start, message)
        XCTAssertEqual(row.totalMinutes, count * 15, message)
        XCTAssertEqual(try blocks(of: row, context).map(\.startMinute), (0..<count).map { $0 * 15 }, message)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<SleepStageBlock>()), count, message)
    }

    func testPacketsOfOneNightAccumulateWhetherOrNotASaveLandsBetweenThem() throws {
        let start = date(6, 9, 23, 5)
        let night = packets(from: start, count: 30)
        let orders: [(String, [PulseEvent])] = [("in order", night), ("reversed", night.reversed()), ("sent twice", night + night)]
        for (name, events) in orders {
            for flushEvery in [Int.max, 7, 1] {
                let context = try TestSupport.makeContext()
                let subscriber = EventPersistenceSubscriber(context: context)
                for (index, event) in events.enumerated() {
                    subscriber.persist(event)
                    if (index + 1).isMultiple(of: flushEvery) { subscriber.flush() }
                }
                try assertWholeNight(context, from: start, packets: 30, "\(name), save every \(flushEvery)")
            }
        }
    }

    func testNightResentAfterADroppedConnectionIsNotDuplicated() throws {
        let start = date(6, 9, 23, 5)
        let night = packets(from: start, count: 30)
        let context = try TestSupport.makeContext()
        let first = EventPersistenceSubscriber(context: context)
        night.prefix(15).forEach(first.persist)
        first.flush()
        let container = try XCTUnwrap(sessions(context).first).id

        let second = EventPersistenceSubscriber(context: context)
        night.forEach(second.persist)
        try assertWholeNight(context, from: start, packets: 30, "half a night, then all of it")
        XCTAssertEqual(try sessions(context).first?.id, container, "the resend extends the stored session")
    }

    /// The middle of a night joins two stored sessions: the later one's blocks move to the earlier one.
    /// Until the save, the store still says they belong to the deleted row.
    func testBlocksMovedBetweenSessionsStayVisibleBeforeTheSave() throws {
        let start = date(6, 9, 23, 5)
        let night = packets(from: start, count: 30)
        let context = try TestSupport.makeContext()
        let subscriber = EventPersistenceSubscriber(context: context)
        (night.prefix(8) + night.suffix(8)).forEach(subscriber.persist)
        subscriber.flush()
        XCTAssertEqual(try sessions(context).count, 2, "a gap of over an hour is two sessions")

        night[8..<22].forEach(subscriber.persist)
        XCTAssertTrue(context.hasChanges, "nothing saved yet")
        try assertWholeNight(context, from: start, packets: 30, "joined")
        night.forEach(subscriber.persist)
        try assertWholeNight(context, from: start, packets: 30, "joined, then sent again")
    }

    func testNightAndNapStayApartAndOtherDaysAreUntouched() throws {
        let start = date(6, 9, 23, 5)
        let context = try TestSupport.makeContext()
        let before = TestSupport.insertSleep(nightStart: date(6, 8, 23), stages: Array(repeating: .rem, count: 60), into: context)
        let after = TestSupport.insertSleep(nightStart: date(6, 10, 23), stages: Array(repeating: .rem, count: 60), into: context)
        let stamps = [before.updatedAt, after.updatedAt]

        let subscriber = EventPersistenceSubscriber(context: context)
        packets(from: date(6, 10, 14), count: 4).forEach(subscriber.persist)
        packets(from: start, count: 30).forEach(subscriber.persist)

        let rows = try sessions(context)
        XCTAssertEqual(rows.map(\.startAt), [date(6, 8, 23), start, date(6, 10, 14), date(6, 10, 23)])
        XCTAssertEqual(rows.map(\.date), [date(6, 9, 0), date(6, 10, 0), date(6, 10, 0), date(6, 11, 0)])
        XCTAssertEqual(rows.map(\.totalMinutes), [60, 450, 60, 60])
        XCTAssertEqual(try rows.map { try blocks(of: $0, context).count }, [60, 30, 4, 60])
        XCTAssertEqual([before.updatedAt, after.updatedAt], stamps)
    }

    /// A row keeps the midnight of the zone it was stored in, so its day key is rarely midnight here.
    func testSessionStoredInAnotherTimeZoneIsFoundByCalendarDay() throws {
        NSTimeZone.default = zone("Asia/Kolkata")
        let context = try TestSupport.makeContext()
        let sameDay = SleepSession(date: date(6, 11, 0), startAt: date(6, 11, 1), endAt: date(6, 11, 2), totalMinutes: 60)
        let previousDay = SleepSession(date: date(6, 10, 0), startAt: date(6, 10, 1), endAt: date(6, 10, 2), totalMinutes: 60)
        context.insert(sameDay)
        context.insert(previousDay)
        for row in [sameDay, previousDay] {
            context.insert(SleepStageBlock(sessionId: row.id, startAt: row.startAt, startMinute: 0, durationMinutes: 60, stage: .light))
        }
        try context.save()

        NSTimeZone.default = zone("America/New_York")
        XCTAssertEqual(sameDay.date, date(6, 10, 14, 30), "11 June in Kolkata began on 10 June in New York")
        let subscriber = EventPersistenceSubscriber(context: context)
        packets(from: sameDay.startAt.addingTimeInterval(3600.0), count: 2).forEach(subscriber.persist)

        XCTAssertEqual(try sessions(context).map(\.id), [previousDay.id, sameDay.id], "no second row for the same night")
        XCTAssertEqual(sameDay.totalMinutes, 90)
        XCTAssertEqual(sameDay.date, date(6, 10, 0))
        XCTAssertEqual(try blocks(of: sameDay, context).count, 3)
        XCTAssertEqual(previousDay.date, date(6, 9, 14, 30), "the day before is not this night's to re-key")
    }

    /// Two rows with the same start: the one stored first is the container, as it always was.
    func testEqualStartsResolveToTheRowStoredFirst() throws {
        let nap = date(6, 10, 14)
        for firstWins in [true, false] {
            let context = try TestSupport.makeContext()
            let empty = SleepSession(date: date(6, 10, 0), startAt: nap, endAt: nap, totalMinutes: 0)
            let other = SleepSession(date: date(6, 10, 0), startAt: nap, endAt: nap, totalMinutes: 0)
            for row in firstWins ? [empty, other] : [other, empty] {
                context.insert(row)
                try context.save()
            }
            EventPersistenceSubscriber(context: context).persist(.sleepTimeline(timestamp: nap, stages: [.light, .light]))
            XCTAssertEqual(try sessions(context).map(\.id), [firstWins ? empty.id : other.id])
        }
    }

    /// New York changes at 2 AM; Havana at midnight, so its day begins at 1 AM or has midnight twice.
    func testNightAcrossADaylightSavingChangeIsOneSession() throws {
        for identifier in ["America/New_York", "America/Havana"] {
            NSTimeZone.default = zone(identifier)
            for changeDay in [date(3, 8, 12), date(11, 1, 12)] {
                let start = Calendar.current.startOfDay(for: changeDay).addingTimeInterval(-75.0 * 60.0)
                let context = try TestSupport.makeContext()
                let subscriber = EventPersistenceSubscriber(context: context)
                for (index, event) in packets(from: start, count: 30).enumerated() {
                    subscriber.persist(event)
                    if index == 11 { subscriber.flush() }
                }
                try assertWholeNight(context, from: start, packets: 30, "\(identifier) \(changeDay)")
                XCTAssertEqual(try sessions(context).first?.date, Calendar.current.startOfDay(for: changeDay))
            }
        }
    }
}
