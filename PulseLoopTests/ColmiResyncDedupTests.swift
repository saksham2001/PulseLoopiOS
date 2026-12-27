import XCTest
import SwiftData
@testable import PulseLoop

/// A Colmi ring has no cursor: every sync resends days of stress, HRV and temperature slots, as the same
/// events other families use for live readings. Slots must be stored once; live readings must all survive.
@MainActor
final class ColmiResyncDedupTests: XCTestCase {
    private func rows(_ kind: MeasurementKind, _ context: ModelContext) throws -> [PulseLoop.Measurement] {
        let kindRaw = kind.rawValue
        return try context.fetch(FetchDescriptor<PulseLoop.Measurement>(
            predicate: #Predicate<PulseLoop.Measurement> { $0.kindRaw == kindRaw },
            sortBy: [SortDescriptor(\.timestamp)]
        ))
    }

    private func frame(_ opcode: UInt8, page: UInt8, _ body: [UInt8]) -> Data {
        var bytes = [opcode, page] + body
        bytes += Array(repeating: 0, count: 15 - bytes.count)
        bytes.append(UInt8(bytes.reduce(0) { ($0 + Int($1)) & 0xff }))
        return Data(bytes)
    }

    /// The first data page of a stress and an HRV day (12 half-hour slots each), decoded and routed the way
    /// a real sync does it.
    private func slotEvents(day: Date, calendar: Calendar, base: UInt8) -> [PulseEvent] {
        [ColmiCommandID.syncStress, ColmiCommandID.syncHRV].flatMap { opcode in
            ColmiDecoder().decodeHistory(
                frame(opcode, page: 1, [0] + (0..<12).map { base + $0 }), day: day, calendar: calendar
            )
        }.flatMap { RingEventBridge.events(for: $0) }
    }

    /// Slots start at local midnight, so zones that sit off the whole hour must match too.
    func testResentSlotsAreStoredOnceInEveryTimeZone() throws {
        for zone in ["America/New_York", "Asia/Kolkata", "Asia/Kathmandu"] {
            let context = try TestSupport.makeContext()
            let subscriber = EventPersistenceSubscriber(context: context)
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
            let day = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_780_000_000))
            let events = slotEvents(day: day, calendar: calendar, base: 30)
            XCTAssertEqual(events.count, 24)

            for _ in 0..<3 {
                events.forEach(subscriber.persist)
                subscriber.persist(.syncProgress(stage: "done"))
                subscriber.flush()
            }

            XCTAssertEqual(try rows(.stress, context).map(\.value), (30..<42).map { Double($0) }, zone)
            XCTAssertEqual(try rows(.hrv, context).map(\.value), (30..<42).map { Double($0) }, zone)
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<DerivedUpdateRow>()), 24, zone)
        }
    }

    /// The ring averages the current half hour as it goes, so a resent slot can carry a newer value. It must
    /// win whether the first copy is still unsaved, already saved, or from before a relaunch.
    func testRevisedSlotTakesTheNewValue() throws {
        let container = try ModelContainerFactory.make(inMemory: true)
        let context = ModelContext(container)
        let subscriber = EventPersistenceSubscriber(context: context)
        let slot = Date(timeIntervalSince1970: 1_780_000_200)

        subscriber.persist(.temperatureSample(celsius: 35.1, timestamp: slot))
        subscriber.persist(.temperatureSample(celsius: 35.2, timestamp: slot))
        subscriber.flush()
        XCTAssertEqual(try rows(.temperature, context).map(\.value), [35.2])

        // The link dropped and the sync restarted: no "done" in between.
        subscriber.persist(.temperatureSample(celsius: 35.3, timestamp: slot))
        subscriber.flush()
        XCTAssertEqual(try rows(.temperature, context).map(\.value), [35.3])

        let relaunched = ModelContext(container)
        let secondRun = EventPersistenceSubscriber(context: relaunched)
        secondRun.persist(.temperatureSample(celsius: 35.4, timestamp: slot))
        secondRun.flush()
        XCTAssertEqual(try rows(.temperature, ModelContext(container)).map(\.value), [35.4])
    }

    /// Live readings carry the instant they were taken. Some rings stamp whole seconds, so two readings can
    /// share one; both are kept.
    func testLiveReadingsAreNeverMerged() throws {
        let context = try TestSupport.makeContext()
        let subscriber = EventPersistenceSubscriber(context: context)
        let instant = Date(timeIntervalSince1970: 1_780_000_207.25)
        let ringSecond = Date(timeIntervalSince1970: 1_780_000_219)

        subscriber.persist(.hrvSample(value: 40, timestamp: instant))
        subscriber.persist(.hrvSample(value: 41, timestamp: instant.addingTimeInterval(0.5)))
        subscriber.persist(.stressSample(value: 50, timestamp: ringSecond))
        subscriber.flush()
        subscriber.persist(.stressSample(value: 51, timestamp: ringSecond))
        subscriber.flush()

        XCTAssertEqual(try rows(.hrv, context).map(\.value), [40, 41])
        XCTAssertEqual(try rows(.stress, context).map(\.value).sorted(), [50, 51])
    }

    /// One packet can carry several kinds, and another source can hold the same slot: neither is a repeat.
    func testOtherKindsAndSourcesAtTheSameSlotAreKept() throws {
        let context = try TestSupport.makeContext()
        let subscriber = EventPersistenceSubscriber(context: context)
        let slot = Date(timeIntervalSince1970: 1_780_000_200)

        subscriber.persist(.historyMeasurement(kind: .hrv, value: 60, timestamp: slot))
        subscriber.persist(.hrvSample(value: 45, timestamp: slot))
        subscriber.persist(.stressSample(value: 30, timestamp: slot))
        subscriber.persist(.temperatureSample(celsius: 35.5, timestamp: slot))
        subscriber.flush()

        XCTAssertEqual(try rows(.hrv, context).map(\.value).sorted(), [45, 60])
        XCTAssertEqual(try rows(.stress, context).map(\.value), [30])
        XCTAssertEqual(try rows(.temperature, context).map(\.value), [35.5])
    }

    /// Copies an older version stored stay where they are; the newest one, which readers show, is kept current.
    func testStoredDuplicatesAreLeftAloneAndTheNewestIsUpdated() throws {
        let context = try TestSupport.makeContext()
        let slot = Date(timeIntervalSince1970: 1_780_000_200)
        for (age, value) in [(300.0, 40.0), (200.0, 41.0), (100.0, 42.0)] {
            let row = PulseLoop.Measurement(kind: .hrv, value: value, unit: "ms", timestamp: slot, source: .colmi)
            row.createdAt = slot.addingTimeInterval(-age)
            context.insert(row)
        }
        try context.save()

        let subscriber = EventPersistenceSubscriber(context: context)
        subscriber.persist(.hrvSample(value: 42, timestamp: slot))
        subscriber.persist(.hrvSample(value: 43, timestamp: slot))
        subscriber.flush()

        XCTAssertEqual(try rows(.hrv, context).map(\.value).sorted(), [40, 41, 43])
    }

    /// A slot inside a running workout is attached to it once, not once per sync.
    func testResentSlotIsLinkedToAWorkoutOnce() throws {
        let context = try TestSupport.makeContext()
        let session = ActivitySession(type: "outdoor_run", status: .recording)
        session.startedAt = Date().addingTimeInterval(-7200)
        context.insert(session)
        try context.save()
        let slot = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 1800).rounded(.down) * 1800)

        let subscriber = EventPersistenceSubscriber(context: context)
        for _ in 0..<3 {
            subscriber.persist(.stressSample(value: 35, timestamp: slot))
            subscriber.persist(.syncProgress(stage: "done"))
        }
        subscriber.flush()

        XCTAssertEqual(ActivityRepository.samples(sessionId: session.id, context: context).count, 1)
    }
}
