import XCTest
@testable import PulseLoop

@MainActor
final class RWfitHistorySyncTests: XCTestCase {
    private final class Writer: RingCommandWriter {
        nonisolated deinit {}
        var payloads: [[UInt8]] = []
        var onWrite: (([UInt8]) -> Void)?
        func enqueue(_ command: Data) {}
        func enqueueTracked(_ command: Data, completion: @escaping @MainActor (Result<Void, Error>) -> Void) {
            let payload = Array(command.dropFirst(6))
            payloads.append(payload)
            completion(.success(()))
            onWrite?(payload)
        }
    }

    private func setup(_ writer: Writer) -> (RWfitHistorySync, RWfitCommandGate) {
        let gate = RWfitCommandGate(writer: writer, legacyCodec: RWfitLegacyCodec(), jlCodec: RWfitJLCodec(), responseTimeout: 0.02)
        gate.framing = .jieli
        let sync = RWfitHistorySync(gate: gate, progressSink: { _ in })
        sync.framing = .jieli
        sync.deviceIdentifier = UUID().uuidString
        sync.persist = { _ in }
        return (sync, gate)
    }

    private func respond(_ payload: [UInt8], gate: RWfitCommandGate) {
        gate.noteJieliFrame(flag: 0x11, triple: .init(cmd: payload[0], key: payload[1], keyFlag: payload[2]), payload: payload)
    }

    private func activityRecord(steps: Int, calories: Int, metres: Int) -> [UInt8] {
        let now = Date()
        let seconds = Int(now.timeIntervalSince1970 - RWfitClock.jieliEpochOffset)
            + TimeZone.current.secondsFromGMT(for: now)
        let stepBytes = [UInt8(steps >> 16), UInt8((steps >> 8) & 0xff), UInt8(steps & 0xff)]
        return RWfitBytes.packU32BE(seconds) + [0] + stepBytes
            + RWfitBytes.packU32BE(calories * 10) + RWfitBytes.packU32BE(metres * 10)
    }

    func testMultiplePagesAreSavedBeforeConsumption() async {
        let writer = Writer()
        let (sync, gate) = setup(writer)
        var reads = 0
        var order: [String] = []
        sync.persist = { events in
            XCTAssertEqual(events.count, 1)
            order.append("save")
        }
        writer.onWrite = { payload in
            if payload[2] == 0x10 {
                reads += 1
                order.append("get")
                self.respond(reads < 3 ? [5, 3, 0x10, 0, 0, 0, UInt8(reads), 70, 0] : [5, 3, 0x10], gate: gate)
            } else {
                order.append("delete")
                self.respond(payload, gate: gate)
            }
        }
        let outcome = await sync.run(types: [.heartRate])
        XCTAssertEqual(outcome, .success(records: 2))
        // Vendor order (`blesdk/service/p.java:62-79`): each page with records is consumed before the
        // next request; the empty page ends the stream unconsumed. Each save precedes its delete.
        XCTAssertEqual(order, ["get", "save", "delete", "get", "save", "delete", "get"])
        gate.cancel()
    }

    func testEmptyStreamIsNeverDeleted() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        RWfitHistoryPersistence.journalDirectoryOverride = directory
        defer {
            RWfitHistoryPersistence.journalDirectoryOverride = nil
            try? FileManager.default.removeItem(at: directory)
        }
        let writer = Writer()
        let (sync, gate) = setup(writer)
        writer.onWrite = { self.respond($0, gate: gate) }
        let outcome = await sync.run(types: [.sleep, .heartRate])
        XCTAssertEqual(outcome, .success(records: 0))
        XCTAssertEqual(writer.payloads, [[5, 5, 0x10], [5, 3, 0x10]])
        gate.cancel()
    }

    func testSaveFailureOnLaterPageConsumesOnlyEarlierPage() async {
        let writer = Writer()
        let (sync, gate) = setup(writer)
        var reads = 0
        var saves = 0
        var order: [String] = []
        sync.persist = { _ in
            saves += 1
            if saves == 2 { throw RWfitSessionError.persistence }
            order.append("save")
        }
        writer.onWrite = { payload in
            if payload[2] == 0x10 {
                reads += 1
                order.append("get")
                self.respond(reads < 3 ? [5, 3, 0x10, 0, 0, 0, UInt8(reads), 70, 0] : [5, 3, 0x10], gate: gate)
            } else {
                order.append("delete")
                self.respond(payload, gate: gate)
            }
        }
        let outcome = await sync.run(types: [.heartRate])
        guard case let .partial(records, _) = outcome else { return XCTFail("Expected partial import, got \(outcome)") }
        XCTAssertEqual(records, 1)
        XCTAssertEqual(order, ["get", "save", "delete", "get"], "The unsaved page must stay on the ring")
        gate.cancel()
    }

    func testTodayStepsLaterPagesAreBareHourlyRecords() async {
        let writer = Writer()
        let (sync, gate) = setup(writer)
        var reads = 0
        var saved: [[RingDecodedEvent]] = []
        sync.persist = { saved.append($0) }
        let total = activityRecord(steps: 12_000, calories: 440, metres: 8_300)
        let record = activityRecord(steps: 5_400, calories: 180, metres: 3_870)
        writer.onWrite = { payload in
            guard payload[2] == 0x10 else { return self.respond(payload, gate: gate) }
            reads += 1
            switch reads {
            case 1: self.respond([5, 0x1a, 0x10] + total + record, gate: gate)
            case 2: self.respond([5, 0x1a, 0x10] + record, gate: gate)
            default: self.respond(payload, gate: gate)
            }
        }
        let outcome = await sync.run(types: [.todaySteps])
        XCTAssertEqual(outcome, .success(records: 3))
        XCTAssertEqual(saved.count, 2)
        guard saved.count == 2, case .hourlyActivityBucket = saved[1].first, saved[1].count == 1 else {
            return XCTFail("A continuation page holds hourly records only, got \(saved)")
        }
        XCTAssertEqual(writer.payloads.filter { $0[2] == 0x30 }.count, 2)
        gate.cancel()
    }

    func testTodayStepsTotalWithoutHourlyRecordsIsImportedButNotConsumed() async {
        let writer = Writer()
        let (sync, gate) = setup(writer)
        var saved: [RingDecodedEvent] = []
        sync.persist = { saved += $0 }
        let header = activityRecord(steps: 1_000, calories: 125, metres: 500)
        writer.onWrite = { _ in self.respond([5, 0x1a, 0x10] + header, gate: gate) }
        let outcome = await sync.run(types: [.todaySteps])
        XCTAssertEqual(outcome, .success(records: 1))
        guard case .activityUpdate? = saved.first else { return XCTFail("Daily total must still be imported") }
        XCTAssertEqual(writer.payloads, [[5, 0x1a, 0x10]], "Vendor ends on an empty item list without deleting")
        gate.cancel()
    }

    func testTodayStepsSavesValidTotalAndKeepsPageWithRejectedDetail() async {
        let writer = Writer()
        let (sync, gate) = setup(writer)
        var saved: [[RingDecodedEvent]] = []
        sync.persist = { saved.append($0) }
        let header = activityRecord(steps: 7_600, calories: 260, metres: 5_200)
        let invalidDetail = activityRecord(steps: 80_000, calories: 100, metres: 400)
        writer.onWrite = { payload in
            let response = payload == [5, 0x1a, 0x10] ? payload + header + invalidDetail : payload
            self.respond(response, gate: gate)
        }

        let outcome = await sync.run(types: [.todaySteps, .heartRate])

        guard case let .partial(records, reason) = outcome,
              saved.count == 1, saved[0].count == 1,
              case let .activityUpdate(_, steps, metres, calories)? = saved[0].first else {
            return XCTFail("Expected only the valid total to be saved, got \(outcome) and \(saved)")
        }
        XCTAssertEqual(records, 1)
        XCTAssertTrue(reason.contains(RWfitHistoryType.todaySteps.label))
        XCTAssertEqual(steps, 7_600)
        XCTAssertEqual(metres, 5_200)
        XCTAssertEqual(calories, 260)
        XCTAssertEqual(writer.payloads, [[5, 0x1a, 0x10], [5, 3, 0x10]],
                       "The rejected page stays on the ring and the next stream is requested")
        gate.cancel()
    }

    func testStorageFailurePreservesRingHistory() async {
        let writer = Writer()
        let (sync, gate) = setup(writer)
        var reads = 0
        sync.persist = { _ in throw RWfitSessionError.persistence }
        writer.onWrite = { payload in
            reads += 1
            self.respond(reads == 1 ? [5, 3, 0x10, 0, 0, 0, 1, 70, 0] : [5, 3, 0x10], gate: gate)
        }
        let outcome = await sync.run(types: [.heartRate])
        guard case .failed = outcome else { return XCTFail("Expected failed persistence, got \(outcome)") }
        XCTAssertFalse(writer.payloads.contains { $0[2] == 0x30 })
        gate.cancel()
    }

    func testMalformedHistoryIsNotConsumed() async {
        let writer = Writer()
        let (sync, gate) = setup(writer)
        var reads = 0
        writer.onWrite = { _ in
            reads += 1
            self.respond(reads == 1 ? [5, 3, 0x10, 99] : [5, 3, 0x10], gate: gate)
        }
        let outcome = await sync.run(types: [.heartRate])
        guard case .failed = outcome else { return XCTFail("Malformed record must fail") }
        XCTAssertFalse(writer.payloads.contains { $0[2] == 0x30 })
        gate.cancel()
    }

    func testSilenceFailsButExplicitEmptyResponseSucceeds() async {
        let silentWriter = Writer()
        let (silentSync, silentGate) = setup(silentWriter)
        let failure = await silentSync.run(types: [.heartRate])
        guard case .failed = failure else { return XCTFail("Silence is not successful empty history") }
        XCTAssertEqual(silentWriter.payloads.count, 3)
        XCTAssertFalse(silentSync.isRunning)
        silentGate.cancel()

        let writer = Writer()
        let (sync, gate) = setup(writer)
        writer.onWrite = { self.respond($0, gate: gate) }
        let success = await sync.run(types: [.heartRate])
        XCTAssertEqual(success, .success(records: 0))
        gate.cancel()
    }

    func testPauseStopsAtPageBoundaryAndResumes() async throws {
        let writer = Writer()
        let (sync, gate) = setup(writer)
        var reads = 0
        writer.onWrite = { payload in
            if payload[2] == 0x10 {
                reads += 1
                if reads == 1 { sync.isPaused = true }
                self.respond(reads == 1 ? [5, 3, 0x10, 0, 0, 0, 1, 70, 0] : payload, gate: gate)
            } else { self.respond(payload, gate: gate) }
        }
        let task = Task { await sync.run(types: [.heartRate]) }
        for _ in 0..<100 where !sync.isPaused { try await Task.sleep(nanoseconds: 5_000_000) }
        try await sync.waitUntilPaused()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(reads, 1)
        sync.isPaused = false
        let outcome = await task.value
        XCTAssertEqual(outcome, .success(records: 1))
        gate.cancel()
    }

    func testSleepPageIsDurableBeforeDeleteAndRetainedOnSaveFailure() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        RWfitHistoryPersistence.journalDirectoryOverride = directory
        defer {
            RWfitHistoryPersistence.journalDirectoryOverride = nil
            try? FileManager.default.removeItem(at: directory)
        }
        let writer = Writer()
        let (sync, gate) = setup(writer)
        let identifier = try XCTUnwrap(sync.deviceIdentifier)
        let page: [UInt8] = [5, 5, 0x10, 0, 0, 0, 1, 2, 0, 1]
        var reads = 0
        var checkedJournal = false
        sync.persist = { _ in throw RWfitSessionError.persistence }
        writer.onWrite = { payload in
            if payload[2] == 0x10 {
                reads += 1
                self.respond(reads == 1 ? page : payload, gate: gate)
            } else {
                XCTAssertEqual(try? RWfitHistoryPersistence.sleepPayload(deviceID: identifier), page)
                checkedJournal = true
                self.respond(payload, gate: gate)
            }
        }
        let outcome = await sync.run(types: [.sleep])
        guard case .failed = outcome else { return XCTFail("Incomplete sleep or failed save must fail") }
        XCTAssertTrue(checkedJournal)
        XCTAssertEqual(try RWfitHistoryPersistence.sleepPayload(deviceID: identifier), page)
        gate.cancel()
    }

    func testSplitSleepSessionSurvivesDelayedDeleteAcknowledgment() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        RWfitHistoryPersistence.journalDirectoryOverride = directory
        defer {
            RWfitHistoryPersistence.journalDirectoryOverride = nil
            try? FileManager.default.removeItem(at: directory)
        }
        let writer = Writer()
        let (sync, gate) = setup(writer)
        let identifier = try XCTUnwrap(sync.deviceIdentifier)
        let request: [UInt8] = [5, 5, 0x10]
        let delete: [UInt8] = [5, 5, 0x30]
        let now = Date()
        let start = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 60).rounded(.down) * 60 - 18_000)
        let firstEpoch = Int(start.timeIntervalSince1970 - RWfitClock.jieliEpochOffset)
            + TimeZone.current.secondsFromGMT(for: now)
        let cycle: [UInt8] = [2, 1, 4]
        let stagesOnRing: [UInt8] = [0x11] + (0..<24).map { cycle[$0 % cycle.count] } + [0x22]
        let intervalMinutes = 11
        let transitions = stagesOnRing.enumerated().map { index, stage in
            RWfitBytes.packU32BE(firstEpoch + index * intervalMinutes * 60) + [stage, 0, 0]
        }
        let firstPage = request + transitions.prefix(23).flatMap { $0 }
        let secondPage = request + transitions.dropFirst(23).flatMap { $0 }
        let assembled = request + transitions.flatMap { $0 }
        var replies = [firstPage, secondPage, request]
        var saved: [RingDecodedEvent] = []
        sync.persist = { events in
            XCTAssertEqual(try RWfitHistoryPersistence.sleepPayload(deviceID: identifier), assembled,
                           "Keep both pages recoverable until the full session is saved")
            saved += events
        }
        writer.onWrite = { payload in
            if payload == delete {
                let staged = replies.count == 2 ? firstPage : assembled
                XCTAssertEqual(try? RWfitHistoryPersistence.sleepPayload(deviceID: identifier), staged,
                               "Each page must be durable before the ring consumes it")
                self.respond(delete, gate: gate)
                return
            }
            guard payload == request, !replies.isEmpty else {
                return XCTFail("Unexpected sleep paging command \(payload)")
            }
            if replies.count == 2 { self.respond(delete, gate: gate) }
            self.respond(replies.removeFirst(), gate: gate)
        }

        let outcome = await sync.run(types: [.sleep])

        XCTAssertEqual(outcome, .success(records: 1))
        XCTAssertEqual(writer.payloads, [request, delete, request, delete, request])
        guard saved.count == 1, case let .sleepTimeline(timestamp, stages)? = saved.first else {
            return XCTFail("Expected one complete sleep session, got \(saved)")
        }
        XCTAssertEqual(timestamp, start)
        XCTAssertEqual(stages.count, (stagesOnRing.count - 1) * intervalMinutes)
        XCTAssertTrue(stages.contains(.rem))
        XCTAssertTrue(try RWfitHistoryPersistence.sleepPayload(deviceID: identifier).isEmpty)
        gate.cancel()
    }

    func testCancellationWhilePausedDoesNotIssueHistoryRequest() async {
        let writer = Writer()
        let (sync, gate) = setup(writer)
        sync.isPaused = true
        let task = Task { await sync.run(types: [.heartRate]) }
        await Task.yield()
        task.cancel()
        let outcome = await task.value
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertTrue(writer.payloads.isEmpty)
        gate.cancel()
    }
    func testReadReplyCannotAcknowledgeDeleteAfterDurableSave() async {
        let writer = Writer()
        let (sync, gate) = setup(writer)
        var reads = 0
        var saved = 0
        sync.persist = { saved += $0.count }
        writer.onWrite = { payload in
            guard payload[2] == 0x10 else {
                self.respond([5, 3, 0x10], gate: gate)
                return
            }
            reads += 1
            self.respond(reads == 1 ? [5, 3, 0x10, 0, 0, 0, 1, 70, 0] : payload, gate: gate)
        }
        let outcome = await sync.run(types: [.heartRate])
        XCTAssertEqual(saved, 1)
        guard case let .partial(records, _) = outcome else { return XCTFail("Saved records must remain visible in partial outcome") }
        XCTAssertEqual(records, 1)
        // The lost delete reply is never retried and ends the stream: no further page is requested.
        XCTAssertEqual(writer.payloads.filter { $0[2] == 0x30 }.count, 1)
        XCTAssertEqual(reads, 1)
        gate.cancel()
    }

    func testIncompleteSleepDoesNotPreventLaterHeartRateImport() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        RWfitHistoryPersistence.journalDirectoryOverride = directory
        defer {
            RWfitHistoryPersistence.journalDirectoryOverride = nil
            try? FileManager.default.removeItem(at: directory)
        }
        let writer = Writer()
        let (sync, gate) = setup(writer)
        let identifier = try XCTUnwrap(sync.deviceIdentifier)
        let sleepPage: [UInt8] = [5, 5, 0x10, 0, 0, 0, 1, 0x11, 0, 0]
        var sleepReads = 0
        var heartReads = 0
        var saved = 0
        sync.persist = { saved += $0.count }
        writer.onWrite = { payload in
            var response = payload
            if payload[2] == 0x10 && payload[1] == 5 {
                sleepReads += 1
                if sleepReads == 1 { response = sleepPage }
            } else if payload[2] == 0x10 && payload[1] == 3 {
                heartReads += 1
                if heartReads == 1 { response = [5, 3, 0x10, 0, 0, 0, 1, 70, 0] }
            }
            self.respond(response, gate: gate)
        }
        let outcome = await sync.run(types: [.sleep, .heartRate])
        guard case let .partial(records, reason) = outcome else { return XCTFail("Expected partial import, got \(outcome)") }
        XCTAssertEqual(records, 1)
        XCTAssertEqual(saved, 1)
        XCTAssertFalse(reason.isEmpty)
        XCTAssertEqual(heartReads, 2)
        XCTAssertEqual(try RWfitHistoryPersistence.sleepPayload(deviceID: identifier), sleepPage,
                       "Unfinished sleep session must remain recoverable")
        gate.cancel()
    }

}
