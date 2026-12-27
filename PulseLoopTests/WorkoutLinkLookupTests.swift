import XCTest
import SwiftData
@testable import PulseLoop

/// Which workout a stored sample attaches to, and when it is refused. `linkSample` and the GPS
/// counter update look rows up by predicate, so these pin the answers for rows that are not saved
/// yet as well as saved ones.
@MainActor
final class WorkoutLinkLookupTests: XCTestCase {

    private func workout(
        _ status: ActivitySessionStatus, startedAgo: TimeInterval, endedAgo: TimeInterval? = nil,
        save: Bool = true, in context: ModelContext
    ) -> ActivitySession {
        let session = ActivitySession(
            type: "run", status: status,
            startedAt: Date().addingTimeInterval(-startedAgo),
            endedAt: endedAgo.map { Date().addingTimeInterval(-$0) },
            useGps: false
        )
        context.insert(session)
        if save { try? context.save() }
        return session
    }

    @discardableResult
    private func link(
        _ kind: MeasurementKind = .heartRate, at timestamp: Date, id: UUID? = UUID(),
        source: MeasurementSource = .live, in context: ModelContext
    ) -> ActivitySample? {
        ActivityRecorderService.linkSample(
            kind: kind, value: 120, timestamp: timestamp, measurementId: id,
            source: source, confidence: .known, context: context
        )
    }

    private func ago(_ seconds: TimeInterval) -> Date { Date().addingTimeInterval(-seconds) }

    // MARK: Which workout

    func testActiveWorkoutWinsOverNewerFinishedOne() throws {
        let context = try TestSupport.makeContext()
        let active = workout(.recording, startedAgo: 3600, in: context)
        _ = workout(.finished, startedAgo: 1800, endedAgo: 300, in: context)

        XCTAssertEqual(link(at: ago(900), in: context)?.sessionId, active.id)
    }

    func testTwoActiveWorkoutsUseTheNewestThatHadStarted() throws {
        let context = try TestSupport.makeContext()
        let older = workout(.recording, startedAgo: 7200, in: context)
        let newer = workout(.recording, startedAgo: 1800, in: context)

        XCTAssertEqual(link(at: ago(60), in: context)?.sessionId, newer.id)
        XCTAssertEqual(link(at: ago(3600), in: context)?.sessionId, older.id, "the newer one had not started yet")
        XCTAssertNil(link(at: ago(9000), in: context), "before both")
        XCTAssertNil(link(at: ago(-600), in: context), "in the future")
    }

    func testPausedAndUnknownStatusCollectAndCancelledDoesNot() throws {
        let context = try TestSupport.makeContext()
        let session = workout(.paused, startedAgo: 1800, in: context)
        XCTAssertEqual(link(at: ago(60), in: context)?.sessionId, session.id)

        // A status written by a newer version reads as `.recording`.
        session.statusRaw = "from_a_newer_version"
        try context.save()
        XCTAssertEqual(session.status, .recording)
        XCTAssertEqual(link(at: ago(50), in: context)?.sessionId, session.id)

        session.status = .cancelled
        session.endedAt = Date()
        try context.save()
        XCTAssertNil(link(at: ago(40), in: context))
    }

    func testFinishedWorkoutAcceptsSamplesForFifteenMinutes() throws {
        let context = try TestSupport.makeContext()
        let session = workout(.finished, startedAgo: 3600, endedAgo: 16 * 60, in: context)
        XCTAssertNil(link(at: ago(1800), source: .history, in: context), "finished 16 minutes ago")

        session.endedAt = ago(14 * 60)
        try context.save()
        XCTAssertEqual(link(at: ago(1800), source: .history, in: context)?.sessionId, session.id, "finished 14 minutes ago")
        XCTAssertNil(link(at: ago(13 * 60), source: .history, in: context), "after the finish")

        session.endedAt = nil
        try context.save()
        XCTAssertNil(link(at: ago(1500), source: .history, in: context), "finished with no end time")
    }

    func testUnsavedWorkoutAndUnsavedStatusChangesCount() throws {
        let context = try TestSupport.makeContext()
        let session = workout(.recording, startedAgo: 7200, save: false, in: context)
        XCTAssertEqual(link(at: ago(1800), in: context)?.sessionId, session.id, "not saved yet")

        // Stored as recording, finished in memory.
        try context.save()
        session.status = .finished
        session.endedAt = ago(3600)
        XCTAssertNil(link(at: ago(5400), in: context), "finished an hour ago, not saved yet")

        // Stored as long finished, changed in memory.
        try context.save()
        session.endedAt = ago(60)
        XCTAssertEqual(link(at: ago(5300), in: context)?.sessionId, session.id, "end time moved, not saved yet")
        session.endedAt = ago(3600)
        try context.save()
        session.status = .recording
        XCTAssertEqual(link(at: ago(5200), in: context)?.sessionId, session.id, "active again, not saved yet")
    }

    // MARK: When a sample is refused

    func testMeasurementLinksToAWorkoutOnce() throws {
        let context = try TestSupport.makeContext()
        _ = workout(.recording, startedAgo: 3600, in: context)
        let id = UUID()

        XCTAssertNotNil(link(at: ago(600), id: id, in: context))
        XCTAssertNil(link(at: ago(600), id: id, in: context), "first link not saved yet")
        try context.save()
        XCTAssertNil(link(at: ago(300), id: id, in: context), "first link saved")

        XCTAssertNotNil(link(at: ago(200), id: nil, in: context))
        XCTAssertNotNil(link(at: ago(200), id: nil, in: context), "no measurement id, nothing to compare")

        // The rule is per workout.
        let second = workout(.recording, startedAgo: 120, in: context)
        XCTAssertEqual(link(at: ago(60), id: id, in: context)?.sessionId, second.id)
    }

    func testRingLogSampleIsRefusedWithin150SecondsOfAnotherSource() throws {
        for saved in [false, true] {
            let context = try TestSupport.makeContext()
            _ = workout(.recording, startedAgo: 7200, in: context)
            let live = ago(3600)
            link(at: live, in: context)
            if saved { try context.save() }

            for offset in [-150.0, -1, 0, 1, 150] {
                XCTAssertNil(link(at: live.addingTimeInterval(offset), source: .history, in: context), "\(offset) s, saved \(saved)")
            }
            XCTAssertNotNil(link(.spo2, at: live, source: .history, in: context), "another kind")
            XCTAssertNotNil(link(at: live, in: context), "live samples are never refused")
            XCTAssertNotNil(link(at: live.addingTimeInterval(151), source: .history, in: context), "after the gap opens")
            XCTAssertNotNil(link(at: live.addingTimeInterval(-151), source: .history, in: context), "before it")
            XCTAssertNotNil(link(at: live.addingTimeInterval(152), source: .history, in: context), "ring log next to ring log")
        }
    }

    func testAnotherWorkoutsLiveSampleDoesNotBlockTheRingLog() throws {
        let context = try TestSupport.makeContext()
        let other = workout(.cancelled, startedAgo: 7200, endedAgo: 60, in: context)
        let session = workout(.recording, startedAgo: 7200, in: context)
        let at = ago(3600)
        context.insert(ActivitySample(sessionId: other.id, kind: "hr", value: 140, unit: "bpm", timestamp: at, source: "live"))
        try context.save()

        XCTAssertEqual(link(at: at, source: .history, in: context)?.sessionId, session.id)
    }

    // MARK: Through the event stream

    func testRingLogAfterFinishFillsOnlyTheGap() throws {
        let context = try TestSupport.makeContext()
        let session = workout(.recording, startedAgo: 7200, in: context)
        let subscriber = EventPersistenceSubscriber(context: context)
        let start = session.startedAt
        // The ring drops out between minutes 30 and 60.
        for minute in Array(0..<30) + Array(60..<110) {
            subscriber.persist(.heartRateSample(bpm: 130, timestamp: start.addingTimeInterval(Double(minute) * 60)))
        }
        session.endedAt = ago(60)
        session.status = .finished
        try context.save()

        for slot in 0..<24 {
            subscriber.persist(.historyMeasurement(kind: .heartRate, value: 90, timestamp: start.addingTimeInterval(Double(slot) * 300)))
        }
        subscriber.flush()

        let filled = ActivityRepository.samples(sessionId: session.id, context: context).filter { $0.source == "history" }
        let slots = filled.map { Int(($0.timestamp.timeIntervalSince(start) / 300).rounded()) }
        XCTAssertEqual(slots, [7, 8, 9, 10, 11, 23], "minutes 35 to 55, and 115 after the last live sample")
        let events = ActivityRepository.events(sessionId: session.id, context: context).filter { $0.kind == "sensor_sample_linked" }
        XCTAssertEqual(events.count, 80 + filled.count)
    }

    func testGpsFixCountsOnItsOwnWorkout() throws {
        let context = try TestSupport.makeContext()
        let other = workout(.recording, startedAgo: 60, in: context)
        let session = workout(.finished, startedAgo: 7200, endedAgo: 3600, save: false, in: context)
        let subscriber = EventPersistenceSubscriber(context: context)
        let at = ago(3700)
        func fix(_ id: UUID, accepted: Bool, at timestamp: Date) {
            subscriber.persist(.gpsPoint(
                sessionId: id, latitude: 40, longitude: -73, altitude: nil, horizontalAccuracy: 5,
                speed: nil, course: nil, accepted: accepted, rejectionReason: accepted ? nil : "accuracy", timestamp: timestamp
            ))
        }
        fix(session.id, accepted: true, at: at)
        XCTAssertEqual(session.gpsPointCount, 1, "workout not saved yet")
        subscriber.flush()
        fix(session.id, accepted: true, at: at.addingTimeInterval(1))
        fix(session.id, accepted: false, at: at.addingTimeInterval(2))
        let unknown = UUID()
        fix(unknown, accepted: true, at: at)
        subscriber.flush()

        XCTAssertEqual(session.gpsPointCount, 2)
        XCTAssertEqual(session.rejectedGpsPointCount, 1)
        XCTAssertEqual(session.lastGpsPointAt, at.addingTimeInterval(1), "a rejected fix does not move it")
        XCTAssertEqual(other.gpsPointCount, 0)
        XCTAssertEqual(ActivityRepository.gpsPoints(sessionId: session.id, context: context).count, 3)
        XCTAssertEqual(ActivityRepository.gpsPoints(sessionId: unknown, context: context).count, 1, "the point is kept without a workout")
    }
}
