import Foundation
import SwiftData
import XCTest
@testable import PulseLoop

@MainActor
final class SleepEditingAndTailTests: XCTestCase {

    func testEditedBlocksExtendsAndTrimsCorrectly() throws {
        let sessionId = UUID()
        let origin = Date(timeIntervalSince1970: 1_700_000_000)
        let block1 = SleepStageBlock(sessionId: sessionId, startAt: origin, startMinute: 0, durationMinutes: 60, stage: .deep)
        let block2 = SleepStageBlock(sessionId: sessionId, startAt: origin.addingTimeInterval(60 * 60), startMinute: 60, durationMinutes: 60, stage: .light)

        // Extend 30 min earlier and 45 min later.
        let newStart = origin.addingTimeInterval(-30 * 60)
        let newEnd = origin.addingTimeInterval(165 * 60)
        let extended = try XCTUnwrap(SleepRecordExtension.editedBlocks(
            blocks: [block1, block2],
            sessionId: sessionId,
            gridOrigin: origin,
            editStart: newStart,
            editEnd: newEnd
        ))
        XCTAssertEqual(extended.count, 4)
        XCTAssertEqual(extended[0].durationMinutes, 30)
        XCTAssertEqual(extended[0].stage, .light)
        XCTAssertEqual(extended[1].durationMinutes, 60)
        XCTAssertEqual(extended[1].stage, .deep)
        XCTAssertEqual(extended[2].durationMinutes, 60)
        XCTAssertEqual(extended[2].stage, .light)
        XCTAssertEqual(extended[3].durationMinutes, 45)
        XCTAssertEqual(extended[3].stage, .light)

        // Trim inside block1 and block2.
        let trimmed = try XCTUnwrap(SleepRecordExtension.editedBlocks(
            blocks: [block1, block2],
            sessionId: sessionId,
            gridOrigin: origin,
            editStart: origin.addingTimeInterval(15 * 60),
            editEnd: origin.addingTimeInterval(90 * 60)
        ))
        XCTAssertEqual(trimmed.count, 2)
        XCTAssertEqual(trimmed[0].durationMinutes, 45)
        XCTAssertEqual(trimmed[1].durationMinutes, 30)
    }

    func testApplyEditSetsManuallyEditedAndPersists() throws {
        let context = try TestSupport.makeContext()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let end = start.addingTimeInterval(360 * 60)
        let session = SleepSession(date: start, startAt: start, endAt: end, totalMinutes: 360)
        context.insert(session)
        let block = SleepStageBlock(sessionId: session.id, startAt: start, startMinute: 0, durationMinutes: 360, stage: .light)
        context.insert(block)
        try context.save()

        let ok = SleepRecordExtension.applyEdit(
            session: session,
            newStartAt: start,
            newEndAt: end.addingTimeInterval(60 * 60),
            context: context
        )
        XCTAssertTrue(ok)
        XCTAssertTrue(session.isManuallyEdited)
        XCTAssertEqual(session.totalMinutes, 420)
    }

    func testSleepTailDetectorRespectsManualEditAndStepsInGap() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let end = start.addingTimeInterval(300 * 60)
        let session = SleepSession(date: start, startAt: start, endAt: end, totalMinutes: 300)
        let window = BedtimeWindow(start: start.addingTimeInterval(-30 * 60), end: end.addingTimeInterval(60 * 60))

        // Valid tail candidate
        let suggestion = SleepTailSuggestionDetector.detect(
            daySessions: [session],
            bedtimeWindows: [window],
            stepBuckets: [],
            isDismissed: { _ in false }
        )
        XCTAssertEqual(suggestion?.gapMinutes, 60)

        // Manually edited session is never re-suggested
        session.isManuallyEdited = true
        XCTAssertNil(SleepTailSuggestionDetector.detect(
            daySessions: [session],
            bedtimeWindows: [window],
            stepBuckets: [],
            isDismissed: { _ in false }
        ))

        // Steps in the gap suppress the suggestion
        session.isManuallyEdited = false
        let stepsBucket = ActivityBucketSample(timestamp: end.addingTimeInterval(15 * 60), steps: 120, distanceMeters: 80, durationMinutes: 15)
        XCTAssertNil(SleepTailSuggestionDetector.detect(
            daySessions: [session],
            bedtimeWindows: [window],
            stepBuckets: [stepsBucket],
            isDismissed: { _ in false }
        ))
    }
}
