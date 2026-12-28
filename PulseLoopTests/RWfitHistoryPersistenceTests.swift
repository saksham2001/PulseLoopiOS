import SQLite3
import SwiftData
import XCTest
@testable import PulseLoop

@MainActor
final class RWfitHistoryPersistenceTests: XCTestCase {
    func testHistoryCommitIsDurableAndIdempotent() throws {
        let context = try TestSupport.makeContext()
        let subscriber = EventPersistenceSubscriber(context: context)
        let timestamp = Date().addingTimeInterval(-60)
        let events: [RingDecodedEvent] = [.historyMeasurement(kind: .heartRate, value: 72, timestamp: timestamp)]
        try subscriber.saveRWfitHistory(events)
        try subscriber.saveRWfitHistory(events)
        XCTAssertFalse(context.hasChanges)
        let rows = try context.fetch(FetchDescriptor<PulseLoop.Measurement>())
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.value, 72)
    }

    func testRejectedHistoryPreventsAnyPageImport() throws {
        let context = try TestSupport.makeContext()
        let subscriber = EventPersistenceSubscriber(context: context)
        XCTAssertThrowsError(try subscriber.saveRWfitHistory([
            .historyMeasurement(kind: .heartRate, value: 72, timestamp: Date()),
            .historyMeasurement(kind: .heartRate, value: 0, timestamp: Date())
        ]))
        XCTAssertTrue(try context.fetch(FetchDescriptor<PulseLoop.Measurement>()).isEmpty)
    }

    func testOverlappingRecoveredSleepExtendsSavedSessionWithoutInflation() throws {
        let context = try TestSupport.makeContext()
        let subscriber = EventPersistenceSubscriber(context: context)
        let start = Date().addingTimeInterval(-6 * 3600)
        try subscriber.saveRWfitHistory([.sleepTimeline(timestamp: start, stages: Array(repeating: .light, count: 30))])
        let aggregate: [RingDecodedEvent] = [.sleepTimeline(timestamp: start, stages: Array(repeating: .light, count: 60))]
        try subscriber.saveRWfitHistory(aggregate)
        try subscriber.saveRWfitHistory(aggregate)
        let blocks = try context.fetch(FetchDescriptor<SleepStageBlock>())
        XCTAssertEqual(blocks.reduce(0) { $0 + $1.durationMinutes }, 60)
    }

    func testRwfitFreshnessRequiresSuccessfulOutcome() throws {
        let context = try TestSupport.makeContext()
        let subscriber = EventPersistenceSubscriber(context: context)
        subscriber.persist(.deviceIdentified(deviceType: .rwfit, wearableModelID: nil,
                                             advertisedName: "SR16", capabilities: []))
        subscriber.persist(.deviceStateChanged(state: .connected, address: nil))
        subscriber.persist(.syncProgress(stage: "done"))
        subscriber.persist(.rwfitSyncOutcome(.failed(reason: "Timeout")))
        subscriber.persist(.rwfitSyncOutcome(.partial(records: 1, reason: "Interrupted")))
        subscriber.persist(.rwfitSyncOutcome(.cancelled))
        let device = try XCTUnwrap(DeviceRepository.current(context: context))
        XCTAssertNil(device.lastSyncAt)
        XCTAssertNil(device.lastFullSyncAt)
        subscriber.persist(.rwfitSyncOutcome(.success(records: 0)))
        XCTAssertNotNil(device.lastSyncAt)
        XCTAssertEqual(device.lastSyncAt, device.lastFullSyncAt)
    }

    func testActivityFailureRollsBackEveryBucketAndRetryImportsOnce() throws {
        let context = try TestSupport.makeContext()
        let subscriber = EventPersistenceSubscriber(context: context)
        let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-24 * 3600)
        let events: [RingDecodedEvent] = [
            .activityBucket(timestamp: start, steps: 1000, distanceMeters: 700),
            .activityBucket(timestamp: start.addingTimeInterval(1800), steps: 2000, distanceMeters: 1400)
        ]
        enum StorageFailure: Error { case unavailable }
        XCTAssertThrowsError(try subscriber.saveRWfitHistory(events, commit: { throw StorageFailure.unavailable }))
        XCTAssertTrue(try context.fetch(FetchDescriptor<ActivityBucketSample>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<ActivityDaily>()).isEmpty,
                      "An intermediate bucket helper must not commit before the transaction's final save")
        try subscriber.saveRWfitHistory(events)
        try subscriber.saveRWfitHistory(events)
        XCTAssertEqual(try context.fetch(FetchDescriptor<ActivityBucketSample>()).count, 2)
        let days = try context.fetch(FetchDescriptor<ActivityDaily>())
        XCTAssertEqual(days.count, 1)
        XCTAssertEqual(days.first?.steps, 3000)
    }

    /// RWfit saves each ring page in its own transaction; a day split across pages must sum once,
    /// even when a page whose delete reply was lost is re-sent and saved again.
    func testActivityDaySplitAcrossPageSavesSumsOnce() throws {
        let context = try TestSupport.makeContext()
        let subscriber = EventPersistenceSubscriber(context: context)
        let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-24 * 3600)
        let first: [RingDecodedEvent] = [.activityBucket(timestamp: start, steps: 1000, distanceMeters: 700)]
        let second: [RingDecodedEvent] = [.activityBucket(timestamp: start.addingTimeInterval(3600), steps: 2000, distanceMeters: 1400)]
        try subscriber.saveRWfitHistory(first)
        try subscriber.saveRWfitHistory(second)
        try subscriber.saveRWfitHistory(second)
        XCTAssertEqual(try context.fetch(FetchDescriptor<ActivityBucketSample>()).count, 2)
        let days = try context.fetch(FetchDescriptor<ActivityDaily>())
        XCTAssertEqual(days.count, 1)
        XCTAssertEqual(days.first?.steps, 3000)
        XCTAssertEqual(days.first?.distanceMeters, 2100)
    }

    func testActivityBucketsPreserveTodaysLargerCumulativeReading() throws {
        let context = try TestSupport.makeContext()
        let subscriber = EventPersistenceSubscriber(context: context)
        let now = Date()
        try subscriber.saveRWfitHistory([
            .activityUpdate(timestamp: now, steps: 8000, distanceMeters: 5600, calories: 300),
            .activityBucket(timestamp: now, steps: 2000, distanceMeters: 1400)
        ])
        let row = try XCTUnwrap(context.fetch(FetchDescriptor<ActivityDaily>()).first)
        XCTAssertEqual(row.steps, 8000)
        XCTAssertEqual(row.distanceMeters, 5600)
        XCTAssertEqual(row.calories, 300)
    }

    func testTodayActivityImportsDayStampedTotalsAndHourlyDetailOnce() throws {
        let context = try TestSupport.makeContext()
        let subscriber = EventPersistenceSubscriber(context: context)
        let day = Calendar.current.startOfDay(for: Date())
        let now = day.addingTimeInterval(4 * 3600)
        let clock = RWfitClock(now: now)
        func epoch(_ timestamp: Date) -> [UInt8] {
            RWfitBytes.packU32BE(Int(timestamp.timeIntervalSince1970 + clock.offsetSeconds - RWfitClock.jieliEpochOffset))
        }
        let total = epoch(day.addingTimeInterval(18 * 3600)) + [0, 0, 0x1f, 0x40]
            + RWfitBytes.packU32BE(3000) + RWfitBytes.packU32BE(56_000)
        let hour = epoch(day) + [0, 0, 0x19, 0x64]
            + RWfitBytes.packU32BE(2250) + RWfitBytes.packU32BE(42_000)
        let decoder = RWfitDecoder(clock: clock)
        let events = try decoder.validatedJieliHistory(key: 0x1a, payload: [5, 0x1a, 0x10] + total + hour, now: now)
        try subscriber.saveRWfitHistory(events)
        try subscriber.saveRWfitHistory(events)
        let days = try context.fetch(FetchDescriptor<ActivityDaily>())
        let buckets = try context.fetch(FetchDescriptor<ActivityBucketSample>())
        XCTAssertEqual(days.count, 1)
        XCTAssertEqual(days.first?.date, day)
        XCTAssertEqual(days.first?.steps, 8000)
        XCTAssertEqual(days.first?.distanceMeters, 5600)
        XCTAssertEqual(days.first?.calories, 300)
        XCTAssertEqual(buckets.count, 1)
        XCTAssertEqual(buckets.first?.steps, 6500)

        let tomorrow = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: day))
        let futureTotal = try decoder.validatedJieliHistory(
            key: 0x1a, payload: [5, 0x1a, 0x10] + epoch(tomorrow) + total.dropFirst(4), now: now
        )
        let futureEvent = try XCTUnwrap(futureTotal.first)
        XCTAssertEqual(RingEventBridge.activityRejection(for: futureEvent, now: now), "timestamp")
    }

    // MARK: a page only touches the rows it matches

    private func midnight(daysAgo: Int) -> Date { TestSupport.day(-daysAgo) }

    private func heartRates(_ context: ModelContext) throws -> [PulseLoop.Measurement] {
        try context.fetch(FetchDescriptor<PulseLoop.Measurement>(sortBy: [SortDescriptor(\.timestamp), SortDescriptor(\.value)]))
    }

    /// Duplicates inside a page, out-of-order records and a page crossing midnight all land once, and
    /// the page the ring re-sends after a dropped connection adds nothing.
    func testPageSpanningMidnightWithDuplicatesStoresEachSampleOnce() throws {
        let context = try TestSupport.makeContext()
        let subscriber = EventPersistenceSubscriber(context: context)
        let midnight = midnight(daysAgo: 1)
        func sample(_ value: Double, _ offset: TimeInterval) -> RingDecodedEvent {
            .historyMeasurement(kind: .heartRate, value: value, timestamp: midnight.addingTimeInterval(offset))
        }
        let page = [sample(60, 300), sample(61, -300), sample(62, 0), sample(63, 300), sample(64, -0.5), sample(65, -300)]
        for _ in 0..<2 {
            try subscriber.saveRWfitHistory(page)
            let rows = try heartRates(context)
            XCTAssertEqual(rows.map { $0.timestamp.timeIntervalSince(midnight) }, [-300, -0.5, 0, 300])
            XCTAssertEqual(rows.map(\.value), [65, 64, 62, 63], "The last record for a timestamp wins")
        }
    }

    /// Only a history row of the same kind at the exact timestamp is the same sample.
    func testRevisedSampleUpdatesOnlyItsOwnStoredRow() throws {
        let context = try TestSupport.makeContext()
        let subscriber = EventPersistenceSubscriber(context: context)
        let time = midnight(daysAgo: 1).addingTimeInterval(3600)
        let (before, after) = (time.addingTimeInterval(-600), time.addingTimeInterval(600))
        TestSupport.insertMeasurement(kind: .heartRate, value: 50, timestamp: time, source: .history, into: context)
        TestSupport.insertMeasurement(kind: .heartRate, value: 51, timestamp: time, source: .live, into: context)
        TestSupport.insertMeasurement(kind: .heartRate, value: 52, timestamp: before, source: .history, into: context)
        TestSupport.insertMeasurement(kind: .heartRate, value: 53, timestamp: after, source: .mock, into: context)
        TestSupport.insertMeasurement(kind: .spo2, value: 97, timestamp: time, source: .history, into: context)
        try subscriber.saveRWfitHistory([
            .historyMeasurement(kind: .heartRate, value: 70, timestamp: time),
            .historyMeasurement(kind: .heartRate, value: 71, timestamp: after)
        ])
        let rows = try heartRates(context)
        XCTAssertEqual(rows.map(\.value), [52, 51, 70, 97, 53, 71])
        XCTAssertEqual(rows.map(\.sourceRaw), ["history", "live", "history", "history", "mock", "history"])
    }

    /// Live events wait unsaved in the same context while a page is saved; the page must still see them.
    func testPageMatchesRowsStillWaitingToBeSaved() throws {
        let context = try TestSupport.makeContext()
        let subscriber = EventPersistenceSubscriber(context: context)
        let time = midnight(daysAgo: 1).addingTimeInterval(7200)
        subscriber.persist(.historyMeasurement(kind: .heartRate, value: 60, timestamp: time))
        subscriber.persist(.sleepTimeline(timestamp: time, stages: Array(repeating: .light, count: 30)))
        subscriber.persist(.activityUpdate(timestamp: time, steps: 10, distanceMeters: 5, calories: 1))
        XCTAssertTrue(context.hasChanges)
        try subscriber.saveRWfitHistory([
            .historyMeasurement(kind: .heartRate, value: 75, timestamp: time),
            .sleepTimeline(timestamp: time, stages: Array(repeating: .light, count: 45)),
            .activityBucket(timestamp: time, steps: 400, distanceMeters: 300)
        ])
        XCTAssertEqual(try heartRates(context).map(\.value), [75])
        XCTAssertEqual(try context.fetch(FetchDescriptor<SleepSession>()).map(\.totalMinutes), [45])
        XCTAssertEqual(try context.fetch(FetchDescriptor<SleepStageBlock>()).map(\.durationMinutes), [45])
        XCTAssertEqual(try context.fetch(FetchDescriptor<ActivityDaily>()).map(\.steps), [400])
    }

    /// A day total sums every bucket stored for that day, not only the ones on the page.
    func testActivityPageSumsStoredBucketsAndLeavesOtherDaysAlone() throws {
        let context = try TestSupport.makeContext()
        let subscriber = EventPersistenceSubscriber(context: context)
        let (older, day) = (midnight(daysAgo: 3), midnight(daysAgo: 2))
        for (offset, steps) in [(0.0, 100), (3600.0, 200), (7200.0, 400)] {
            context.insert(ActivityBucketSample(timestamp: day.addingTimeInterval(offset), steps: steps, distanceMeters: 10))
        }
        // Stored while the phone was in another time zone, so its day is that zone's midnight.
        let abroad = ActivityBucketSample(timestamp: day.addingTimeInterval(10_800), steps: 800, distanceMeters: 10)
        abroad.date = day.addingTimeInterval(-7200)
        context.insert(abroad)
        TestSupport.insertActivity(date: older, steps: 5000, distanceMeters: 4000, into: context)
        try subscriber.saveRWfitHistory([
            .activityBucket(timestamp: day.addingTimeInterval(3600), steps: 250, distanceMeters: 20),
            .activityBucket(timestamp: day.addingTimeInterval(10_800), steps: 900, distanceMeters: 30),
            .activityBucket(timestamp: day.addingTimeInterval(-60), steps: 7, distanceMeters: 5)
        ])
        let buckets = try context.fetch(FetchDescriptor<ActivityBucketSample>(sortBy: [SortDescriptor(\.startEpoch)]))
        XCTAssertEqual(buckets.map(\.steps), [7, 100, 250, 400, 900])
        let days = try context.fetch(FetchDescriptor<ActivityDaily>(sortBy: [SortDescriptor(\.date)]))
        XCTAssertEqual(days.map(\.date), [older, day])
        XCTAssertEqual(days.map(\.steps), [7, 750])
        XCTAssertEqual(days.map(\.distanceMeters), [5, 40])
    }

    /// Recovered sleep merges into its own night, including a second timeline for that night in the same
    /// page, while the nights on either side keep their blocks.
    func testSleepPageMergesIntoItsOwnNightOnly() throws {
        let context = try TestSupport.makeContext()
        let subscriber = EventPersistenceSubscriber(context: context)
        for daysAgo in 1...3 {
            let start = midnight(daysAgo: daysAgo).addingTimeInterval(-1800)
            try subscriber.saveRWfitHistory([.sleepTimeline(timestamp: start, stages: Array(repeating: .deep, count: 60))])
        }
        let night = midnight(daysAgo: 2)
        let page: [RingDecodedEvent] = [
            .sleepTimeline(timestamp: night, stages: Array(repeating: .rem, count: 60)),
            .sleepTimeline(timestamp: night.addingTimeInterval(3600), stages: Array(repeating: .light, count: 20))
        ]
        for _ in 0..<2 {
            try subscriber.saveRWfitHistory(page)
            let sessions = try context.fetch(FetchDescriptor<SleepSession>(sortBy: [SortDescriptor(\.date)]))
            XCTAssertEqual(sessions.map(\.date), [3, 2, 1].map { midnight(daysAgo: $0) })
            XCTAssertEqual(sessions.map(\.totalMinutes), [60, 110, 60])
            let blocks = try context.fetch(FetchDescriptor<SleepStageBlock>(sortBy: [SortDescriptor(\.startAt)]))
            XCTAssertEqual(blocks.map(\.stage), [.deep, .deep, .rem, .light, .deep])
            XCTAssertEqual(blocks.map(\.durationMinutes), [60, 30, 60, 20, 60])
            XCTAssertEqual(blocks.map(\.sessionId), [0, 1, 1, 1, 2].map { sessions[$0].id })
        }
    }

    /// A save that fails after every row was changed must leave the stored account exactly as it was, so
    /// the page still on the ring can be delivered again.
    func testFailedCommitRestoresStoredRowsAndRetryApplies() throws {
        let context = try TestSupport.makeContext()
        let subscriber = EventPersistenceSubscriber(context: context)
        let day = midnight(daysAgo: 2)
        func page(_ value: Double, _ steps: Int, _ minutes: Int) -> [RingDecodedEvent] {
            [.historyMeasurement(kind: .heartRate, value: value, timestamp: day),
             .activityBucket(timestamp: day, steps: steps, distanceMeters: Double(steps)),
             .sleepTimeline(timestamp: day, stages: Array(repeating: .light, count: minutes))]
        }
        func stored() throws -> [Double] {
            let fresh = ModelContext(context.container)
            return try fresh.fetch(FetchDescriptor<PulseLoop.Measurement>()).map(\.value)
                + fresh.fetch(FetchDescriptor<ActivityBucketSample>()).map { Double($0.steps) }
                + fresh.fetch(FetchDescriptor<ActivityDaily>()).map(\.distanceMeters)
                + fresh.fetch(FetchDescriptor<SleepSession>()).map { Double($0.totalMinutes) }
                + fresh.fetch(FetchDescriptor<SleepStageBlock>()).map { Double($0.durationMinutes) }
        }
        try subscriber.saveRWfitHistory(page(60, 100, 30))
        enum StorageFailure: Error { case unavailable }
        XCTAssertThrowsError(try subscriber.saveRWfitHistory(page(80, 500, 90), commit: { throw StorageFailure.unavailable }))
        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(try stored(), [60, 100, 100, 30, 30])
        try subscriber.saveRWfitHistory(page(80, 500, 90))
        XCTAssertEqual(try stored(), [80, 500, 500, 90, 90])
    }

    /// The database itself refuses the save, which only a store on disk can do: hide the audit table, so
    /// the preflight reads succeed and the final commit fails. Whatever is saved between the failure and
    /// the second delivery, the page must end up on disk, because success erases it from the ring.
    func testPageRedeliveredAfterDatabaseRefusedSaveIsStored() throws {
        let page: [RingDecodedEvent] = (0..<5).map {
            .historyMeasurement(kind: .heartRate, value: 66, timestamp: midnight(daysAgo: 1).addingTimeInterval(Double($0) * 300))
        }
        for savesEmptyPageBetween in [false, true] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
            let url = directory.appendingPathComponent("default.store")
            let schema = try ModelContainerFactory.make(inMemory: true).schema
            let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: url)])
            let context = ModelContext(container)
            let subscriber = EventPersistenceSubscriber(context: context)
            TestSupport.insertMeasurement(kind: .spo2, value: 97, timestamp: midnight(daysAgo: 1), source: .history, into: context)

            try execute("ALTER TABLE ZDERIVEDUPDATEROW RENAME TO HIDDEN", on: url)
            XCTAssertThrowsError(try subscriber.saveRWfitHistory(page))
            try execute("ALTER TABLE HIDDEN RENAME TO ZDERIVEDUPDATEROW", on: url)
            if savesEmptyPageBetween { try subscriber.saveRWfitHistory([]) }

            try subscriber.saveRWfitHistory(page)
            let stored = try ModelContext(container).fetch(FetchDescriptor<PulseLoop.Measurement>())
            XCTAssertEqual(stored.filter { $0.kind == .heartRate }.count, 5)
        }
    }

    private func execute(_ sql: String, on url: URL) throws {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        XCTAssertEqual(sqlite3_open(url.path, &database), SQLITE_OK)
        sqlite3_busy_timeout(database, 2000)
        XCTAssertEqual(sqlite3_exec(database, sql, nil, nil, nil), SQLITE_OK, sql)
    }

    func testSleepJournalSurvivesReloadAndDeduplicatesRetriesPerDevice() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        RWfitHistoryPersistence.journalDirectoryOverride = directory
        defer {
            RWfitHistoryPersistence.journalDirectoryOverride = nil
            try? FileManager.default.removeItem(at: directory)
        }
        let device = UUID().uuidString
        let other = UUID().uuidString
        let pageID = UUID()
        let first: [UInt8] = [3, 4, 5, 11, 12, 13, 14, 2, 0, 0]
        let second: [UInt8] = [3, 4, 5, 21, 22, 23, 24, 3, 0, 0]
        try RWfitHistoryPersistence.stageSleepPage(first, deviceID: device, pageID: pageID)
        try RWfitHistoryPersistence.stageSleepPage(first, deviceID: device, pageID: pageID)
        try RWfitHistoryPersistence.stageSleepPage(first, deviceID: device, pageID: UUID())
        try RWfitHistoryPersistence.stageSleepPage(second, deviceID: device, pageID: UUID())
        XCTAssertEqual(try RWfitHistoryPersistence.sleepPayload(deviceID: device), first + second.dropFirst(3))
        XCTAssertEqual(try RWfitHistoryPersistence.sleepPayload(deviceID: other), [])
        try RWfitHistoryPersistence.clearSleepPages(deviceID: device)
        XCTAssertEqual(try RWfitHistoryPersistence.sleepPayload(deviceID: device), [])
    }
}
