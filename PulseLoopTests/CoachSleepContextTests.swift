import Foundation
import SwiftData
import XCTest
@testable import PulseLoop

@MainActor
final class CoachSleepContextTests: XCTestCase {
    private let day = "2026-06-01"

    func testLatestDaytimeSessionAndOvernightSleepAreDistinct() async throws {
        let context = try TestSupport.makeContext()
        let night = try insertSleep(hour: 23, minute: 25, dayOffset: -1, duration: 405, stage: .deep, into: context)
        let daytime = try insertSleep(hour: 15, minute: 30, duration: 52, stage: .light, into: context)
        TestSupport.insertActivity(date: night.date, source: "mock", into: context)
        try context.save()

        let packet = CoachContextBuilder.build(context: context, now: try localTime(hour: 19), includeNutrition: false)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let packetJSON = try object(encoder.encode(packet))
        XCTAssertEqual(packetJSON["is_demo_data"] as? Bool, true)
        try assertRecord(packetJSON["last_night_sleep"], matches: night, timing: "overnight")
        try assertRecord(packetJSON["latest_sleep"], matches: daytime, timing: "daytime")

        let summary = try await tool("get_daily_summary", arguments: ["date": day], context: context)
        try assertRecord(summary["sleep"], matches: night, timing: "overnight")
        try assertRecord(summary["overnight_sleep"], matches: night, timing: "overnight")
        let sessions = try XCTUnwrap(summary["sleep_sessions"] as? [[String: Any]])
        XCTAssertEqual(sessions.count, 2)
        try assertRecord(sessions.last, matches: daytime, timing: "daytime")
    }

    func testDaytimeAndLegacySleepDoNotSupplyAnOvernightReading() async throws {
        let context = try TestSupport.makeContext()
        let daytime = try insertSleep(hour: 15, minute: 30, duration: 52, stage: .light, into: context)
        let legacy = SleepSession(date: daytime.date, startAt: daytime.date, endAt: daytime.date, totalMinutes: 40)
        context.insert(legacy)
        try context.save()

        let now = try localTime(hour: 19)
        let packet = CoachContextBuilder.build(context: context, now: now, includeNutrition: false)
        XCTAssertEqual(packet.latestSleep?.totalMin, 52)
        XCTAssertNil(packet.lastNightSleep)
        XCTAssertNil(CoachAnomalyDetector.detect(NotificationContextBuilder.build(slot: .morning, context: context, now: now)))

        let summary = try await tool("get_daily_summary", arguments: ["date": day], context: context)
        XCTAssertTrue(summary["overnight_sleep"] is NSNull)
        let sessions = try XCTUnwrap(summary["sleep_sessions"] as? [[String: Any]])
        let unknown = try XCTUnwrap(sessions.first { $0["session_timing"] as? String == "unknown" })
        XCTAssertEqual(unknown["total_min"] as? Int, 40)
        XCTAssertNil(unknown["start_at"])
        XCTAssertNil(unknown["end_at"])
        let overnight = try await chart(type: "bar", scope: nil, context: context)
        XCTAssertTrue(overnight.data.isEmpty)
    }

    func testChartAndSeriesRespectSleepScope() async throws {
        let context = try TestSupport.makeContext()
        try insertSleep(hour: 0, minute: 25, duration: 405, stage: .deep, into: context)
        try insertSleep(hour: 15, minute: 30, duration: 52, stage: .light, into: context)
        try context.save()

        let overnight = try await chart(type: "bar", scope: nil, context: context)
        XCTAssertEqual(overnight.data.map(\.x), [day])
        XCTAssertEqual(overnight.data.map(\.y), [405])
        let daytime = try await chart(type: "bar", scope: "daytime", context: context)
        XCTAssertEqual(daytime.data.map(\.x), [day])
        XCTAssertEqual(daytime.data.map(\.y), [52])
        let combined = try await chart(type: "bar", scope: "all", context: context)
        XCTAssertEqual(combined.data.map(\.x), [day])
        XCTAssertEqual(combined.data.map(\.y), [457])

        let stages = try await chart(type: "sleep_stage", scope: nil, context: context)
        XCTAssertEqual(stages.data.map(\.series), ["deep"])
        let daytimeStages = try await chart(type: "sleep_stage", scope: "daytime", context: context)
        XCTAssertEqual(daytimeStages.data.map(\.series), ["light"])

        let series = try await tool("get_metric_series", arguments: [
            "metric": "sleep", "start": day, "end": day, "granularity": "day", "sleep_scope": NSNull(),
        ], context: context)
        XCTAssertEqual(series["sleep_scope"] as? String, "overnight")
        let points = try XCTUnwrap(series["points"] as? [[String: Any]])
        XCTAssertEqual(points.count, 1)
        XCTAssertEqual(points.first?["y"] as? Double, 405)
    }

    private func localTime(hour: Int, minute: Int = 0, dayOffset: Int = 0) throws -> Date {
        let reference = try XCTUnwrap(CoachDataAccess.parseLocalDate(day))
        let date = TestSupport.day(dayOffset, from: reference)
        return try XCTUnwrap(Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: date))
    }

    @discardableResult
    private func insertSleep(
        hour: Int, minute: Int, dayOffset: Int = 0, duration: Int, stage: SleepStage, into context: ModelContext
    ) throws -> SleepSession {
        let start = try localTime(hour: hour, minute: minute, dayOffset: dayOffset)
        let date = Calendar.current.wakingDay(forSleepStart: start)
        let end = start.addingTimeInterval(Double(duration) * 60)
        let session = SleepSession(date: date, startAt: start, endAt: end, totalMinutes: duration)
        context.insert(session)
        context.insert(SleepStageBlock(sessionId: session.id, startAt: start, startMinute: 0, durationMinutes: duration, stage: stage))
        return session
    }

    private func assertRecord(_ raw: Any?, matches session: SleepSession, timing: String) throws {
        let record = try XCTUnwrap(raw as? [String: Any])
        XCTAssertEqual(record["date"] as? String, day)
        XCTAssertEqual(record["session_timing"] as? String, timing)
        XCTAssertEqual(record["total_min"] as? Int, session.totalMinutes)
        XCTAssertEqual(record["start_at"] as? String, CoachDataAccess.isoString(session.startAt))
        XCTAssertEqual(record["end_at"] as? String, CoachDataAccess.isoString(session.endAt))
    }

    private func chart(type: String, scope: String?, context: ModelContext) async throws -> CoachChart {
        var arguments: [String: Any] = [
            "chart_type": type, "title": "Sleep", "metric": "sleep",
            "start": day, "end": day, "granularity": "day", "annotations": [],
        ]
        if let scope { arguments["sleep_scope"] = scope }
        let result = try await tool("prepare_chart", arguments: arguments, context: context)
        let data = try JSONSerialization.data(withJSONObject: try XCTUnwrap(result["chart"]))
        return try JSONDecoder().decode(CoachChart.self, from: data)
    }

    private func tool(_ name: String, arguments: [String: Any], context: ModelContext) async throws -> [String: Any] {
        let flags = CoachFeatureFlags(settings: .default, hasAPIKey: false)
        let tool = try XCTUnwrap(ToolRegistry(flags: flags).tool(named: name))
        let execution = ToolExecutionContext(modelContext: context, flags: flags)
        let result = try await tool.run(JSONSerialization.data(withJSONObject: arguments), execution)
        XCTAssertFalse(result.isError, result.jsonString)
        return try object(Data(result.jsonString.utf8))
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
