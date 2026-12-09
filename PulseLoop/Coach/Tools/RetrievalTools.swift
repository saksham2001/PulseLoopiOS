import Foundation
import SwiftData

/// Read-only retrieval tools. Each maps to existing repositories/services via
/// `CoachDataAccess`; the model never touches SwiftData directly.
@MainActor
enum RetrievalTools {
    static var all: [AnyCoachTool] {
        [profileContext, dailySummary, rangeSummary, metricSeries,
         activitySessions, summarizeSession,
         syncStatus, dataAvailability, sleepTrends, goalProgress, recentAnomalies]
    }

    private static let metricEnum = ["steps", "hr", "spo2", "sleep", "active_minutes", "calories", "distance"]

    // MARK: get_profile_context

    private static var profileContext: AnyCoachTool {
        struct Result: Encodable {
            let profile: CoachContextPacket.ProfileContext
            let device: CoachContextPacket.DeviceContext
            let goals: CoachContextPacket.GoalContext
            let timezone: String
            let dataQualityWarnings: [String]
        }
        return .make(
            name: "get_profile_context",
            label: "Checking your profile and ring status",
            description: "Get user profile, units, timezone, default goals, device sync status, and known data-quality warnings.",
            parameters: JSONSchema.empty,
            argsType: NoArgs.self
        ) { _, ctx in
            let p = CoachPromptBuilder.chatPacket(CoachContextBuilder.build(context: ctx.modelContext))
            return .encoding(Result(profile: p.profile, device: p.device, goals: p.goals,
                                    timezone: p.timezone, dataQualityWarnings: p.dataQualityWarnings))
        }
    }

    // MARK: get_daily_summary

    private struct DateArg: Decodable { let date: String }

    private static var dailySummary: AnyCoachTool {
        .make(
            name: "get_daily_summary",
            label: "Reading that day's ring data",
            description: """
                Fetch activity, biometrics, and sleep for a local date (YYYY-MM-DD). Sleep uses the waking day.
                Read overnight_sleep for last night and sleep_sessions for all recorded sessions, including daytime sleep.
                """,
            parameters: JSONSchema.object(["date": JSONSchema.string], required: ["date"]),
            argsType: DateArg.self
        ) { args, ctx in
            let day = args.date
            let row = CoachDataAccess.activityRow(on: day, context: ctx.modelContext)
            let hr = CoachDataAccess.measurements(kind: .heartRate, start: day, end: day, context: ctx.modelContext).map(\.value)
            let spo2 = CoachDataAccess.measurements(kind: .spo2, start: day, end: day, context: ctx.modelContext).map(\.value)
            let sessions = CoachDataAccess.sleepSessions(start: day, end: day, context: ctx.modelContext)
            let overnight = CoachDataAccess.sleepSessions(sessions, matching: .overnight).max { $0.totalMinutes < $1.totalMinutes }

            var result: [String: Any] = ["date": day, "data_available": (row != nil || !hr.isEmpty || !sessions.isEmpty)]
            if let row {
                result["activity"] = [
                    "steps": row.steps, "calories": row.calories,
                    "distance_km": (row.distanceMeters / 1000).rounded(toPlaces: 2),
                    "active_minutes": row.activeMinutes,
                ]
            }
            result["hr"] = encodeStats(CoachDataAccess.stats(hr))
            result["spo2"] = encodeStats(CoachDataAccess.stats(spo2))
            result["sleep_sessions"] = sessions.map(sleepRecord)
            result["overnight_sleep"] = overnight.map(sleepRecord) as Any? ?? NSNull()
            if let primary = overnight ?? sessions.max(by: { $0.totalMinutes < $1.totalMinutes }) {
                result["sleep"] = sleepRecord(primary)
            }
            return .object(result)
        }
    }

    private static func sleepRecord(_ session: SleepSession) -> [String: Any] {
        var record: [String: Any] = [
            "date": CoachDataAccess.localDateString(session.date),
            "total_min": session.totalMinutes,
            "score": session.score as Any,
            "session_timing": CoachDataAccess.sleepTiming(for: session).rawValue,
            "confidence": "medium",
            "note": DataQualityAnalyzer.sleepDecoderNote,
        ]
        if session.endAt > session.startAt {
            record["start_at"] = CoachDataAccess.isoString(session.startAt)
            record["end_at"] = CoachDataAccess.isoString(session.endAt)
        }
        return record
    }

    // MARK: get_range_summary

    private struct RangeArg: Decodable {
        let startDate: String, endDate: String, granularity: String, include: [String]
        enum CodingKeys: String, CodingKey {
            case startDate = "start_date", endDate = "end_date", granularity, include
        }
    }

    private static var rangeSummary: AnyCoachTool {
        .make(
            name: "get_range_summary",
            label: "Fetching your ring data for that range",
            description: """
                Fetch activity, HR, SpO2, and sleep summaries for a date range.
                For overnight sleep use avg_overnight_min and overnight_days.
                """,
            parameters: JSONSchema.object([
                "start_date": JSONSchema.string,
                "end_date": JSONSchema.string,
                "granularity": JSONSchema.enumString(["day", "week", "month"]),
                "include": JSONSchema.array(JSONSchema.enumString(["activity", "hr", "spo2", "sleep", "goals"])),
            ], required: ["start_date", "end_date", "granularity", "include"]),
            argsType: RangeArg.self
        ) { args, ctx in
            let include = Set(args.include)
            var result: [String: Any] = [
                "start_date": args.startDate, "end_date": args.endDate, "granularity": args.granularity,
            ]
            if include.contains("activity") || include.contains("goals") {
                let rows = CoachDataAccess.activityRows(start: args.startDate, end: args.endDate, context: ctx.modelContext)
                let totalSteps: Int = rows.reduce(0) { $0 + $1.steps }
                let totalCalories: Double = rows.reduce(0.0) { $0 + $1.calories }
                let totalActive: Int = rows.reduce(0) { $0 + $1.activeMinutes }
                let totals: [String: Any] = [
                    "steps": totalSteps,
                    "calories": totalCalories.rounded(toPlaces: 0),
                    "active_minutes": totalActive,
                ]
                let days: [[String: Any]] = rows.map { row in
                    ["date": CoachDataAccess.localDateString(row.date),
                     "steps": row.steps,
                     "active_minutes": row.activeMinutes]
                }
                var activity: [String: Any] = ["days_available": rows.count, "totals": totals, "days": days]
                activity["avg_steps"] = rows.isEmpty ? NSNull() : totalSteps / rows.count
                result["activity"] = activity
            }
            if include.contains("hr") {
                let hr = CoachDataAccess.measurements(kind: .heartRate, start: args.startDate, end: args.endDate, context: ctx.modelContext).map(\.value)
                result["hr"] = encodeStats(CoachDataAccess.stats(hr))
            }
            if include.contains("spo2") {
                let spo2 = CoachDataAccess.measurements(kind: .spo2, start: args.startDate, end: args.endDate, context: ctx.modelContext).map(\.value)
                result["spo2"] = encodeStats(CoachDataAccess.stats(spo2))
            }
            if include.contains("sleep") {
                let sleeps = CoachDataAccess.sleepSessions(start: args.startDate, end: args.endDate, context: ctx.modelContext)
                let avg = sleeps.isEmpty ? nil : sleeps.reduce(0) { $0 + $1.totalMinutes } / sleeps.count
                let overnight = CoachDataAccess.sleepTotalsByWakingDay(sleeps, matching: .overnight)
                result["sleep"] = [
                    "sessions": sleeps.count,
                    "avg_total_min": avg as Any,
                    "avg_total_min_scope": "all_sessions",
                    "overnight_days": overnight.count,
                    "avg_overnight_min": averageSleepMinutes(overnight) as Any,
                    "confidence": "medium",
                    "note": DataQualityAnalyzer.sleepDecoderNote,
                ]
            }
            return .object(result)
        }
    }

    // MARK: get_metric_series

    private struct SeriesArg: Decodable {
        let metric: String, start: String, end: String, granularity: String
        let sleepScope: CoachDataAccess.SleepScope?

        enum CodingKeys: String, CodingKey {
            case metric, start, end, granularity
            case sleepScope = "sleep_scope"
        }
    }

    private static var metricSeries: AnyCoachTool {
        .make(
            name: "get_metric_series",
            label: "Pulling the numbers",
            description: """
                Fetch a metric series. For HR or SpO2 use raw for individual readings, hour for hourly averages, or day for daily averages.
                Sleep sums recorded durations into one value per waking day. Set sleep_scope to overnight, daytime, or all.
                Null defaults to overnight.
                Use null for other metrics.
                """,
            parameters: JSONSchema.object([
                "metric": JSONSchema.enumString(metricEnum),
                "start": JSONSchema.string, "end": JSONSchema.string,
                "granularity": JSONSchema.enumString(["raw", "hour", "day"]),
                "sleep_scope": CoachDataAccess.SleepScope.schema,
            ], required: ["metric", "start", "end", "granularity", "sleep_scope"]),
            argsType: SeriesArg.self
        ) { args, ctx in
            guard let metric = CoachChartMetric.from(args.metric) else { return .error("unknown metric '\(args.metric)'") }
            let sleepScope = args.sleepScope ?? .overnight
            let series = CoachDataAccess.seriesPoints(
                metric: metric, start: args.start, end: args.end, granularity: args.granularity,
                sleepScope: sleepScope, context: ctx.modelContext
            )
            let points = series.map { ["x": $0.x, "y": $0.y] }
            var result: [String: Any] = ["metric": args.metric, "granularity": args.granularity, "count": points.count, "points": points]
            if metric == .sleep {
                result["sleep_scope"] = sleepScope.rawValue
            }
            return .object(result)
        }
    }

    // MARK: get_activity_sessions

    private struct SessionsArg: Decodable {
        let startDate: String, endDate: String, includeSamples: Bool, includeGps: Bool
        enum CodingKeys: String, CodingKey {
            case startDate = "start_date", endDate = "end_date"
            case includeSamples = "include_samples", includeGps = "include_gps"
        }
    }

    private static var activitySessions: AnyCoachTool {
        .make(
            name: "get_activity_sessions",
            label: "Looking up your workouts",
            description: "Fetch saved activity sessions over a date range.",
            parameters: JSONSchema.object([
                "start_date": JSONSchema.string, "end_date": JSONSchema.string,
                "include_samples": JSONSchema.boolean, "include_gps": JSONSchema.boolean,
            ], required: ["start_date", "end_date", "include_samples", "include_gps"]),
            argsType: SessionsArg.self
        ) { args, ctx in
            let sessions = CoachDataAccess.activitySessions(start: args.startDate, end: args.endDate, context: ctx.modelContext)
            let out = sessions.map { sessionDict($0, includeSamples: args.includeSamples, includeGps: args.includeGps, context: ctx.modelContext) }
            return .object(["count": out.count, "sessions": out])
        }
    }

    // MARK: summarize_activity_session

    private struct SessionIdArg: Decodable {
        let activityId: String
        enum CodingKeys: String, CodingKey { case activityId = "activity_id" }
    }

    private static var summarizeSession: AnyCoachTool {
        .make(
            name: "summarize_activity_session",
            label: "Summarizing that workout",
            description: "Compute summary statistics for one activity session (duration, distance, HR, SpO2, GPS availability).",
            parameters: JSONSchema.object(["activity_id": JSONSchema.string], required: ["activity_id"]),
            argsType: SessionIdArg.self
        ) { args, ctx in
            guard let uuid = UUID(uuidString: args.activityId),
                  let session = ActivityRepository.sessions(context: ctx.modelContext).first(where: { $0.id == uuid }) else {
                return .error("activity '\(args.activityId)' not found")
            }
            return .object(sessionDict(session, includeSamples: true, includeGps: true, context: ctx.modelContext))
        }
    }

    // MARK: get_sync_status

    private static var syncStatus: AnyCoachTool {
        .make(
            name: "get_sync_status",
            label: "Checking ring connection",
            description: "Get the ring's current connection state, battery, last sync time, and whether data is demo/sample.",
            parameters: JSONSchema.empty, argsType: NoArgs.self
        ) { _, ctx in
            let device = DeviceRepository.current(context: ctx.modelContext)
            let summary = MetricsService.buildTodaySummary(context: ctx.modelContext)
            return .object([
                "device_name": device?.name as Any,
                "state": (device?.state ?? .idle).rawValue,
                "battery_percent": device?.batteryPercent as Any,
                "last_sync_at": device?.lastSyncAt.map(CoachDataAccess.isoString) as Any,
                "last_connected_at": device?.lastConnectedAt.map(CoachDataAccess.isoString) as Any,
                "is_demo": summary.isDemo,
            ])
        }
    }

    // MARK: get_data_availability

    private struct AvailArg: Decodable { let start: String, end: String }

    private static var dataAvailability: AnyCoachTool {
        .make(
            name: "get_data_availability",
            label: "Checking what data exists",
            description: "Report how many readings exist per metric in a date range, plus data-quality warnings. Call before answering range questions.",
            parameters: JSONSchema.object(["start": JSONSchema.string, "end": JSONSchema.string], required: ["start", "end"]),
            argsType: AvailArg.self
        ) { args, ctx in
            let act = CoachDataAccess.activityRows(start: args.start, end: args.end, context: ctx.modelContext)
            let hr = CoachDataAccess.measurements(kind: .heartRate, start: args.start, end: args.end, context: ctx.modelContext)
            let spo2 = CoachDataAccess.measurements(kind: .spo2, start: args.start, end: args.end, context: ctx.modelContext)
            let sleep = CoachDataAccess.sleepSessions(start: args.start, end: args.end, context: ctx.modelContext)
            let overnight = CoachDataAccess.sleepTotalsByWakingDay(sleep, matching: .overnight)
            let workouts = CoachDataAccess.activitySessions(start: args.start, end: args.end, context: ctx.modelContext)
            let packet = CoachPromptBuilder.chatPacket(CoachContextBuilder.build(context: ctx.modelContext))
            return .object([
                "start": args.start, "end": args.end,
                "available_metrics": [
                    "activity_days": act.count, "heart_rate": hr.count, "spo2": spo2.count,
                    "sleep_nights": overnight.count, "sleep_sessions": sleep.count, "workouts": workouts.count,
                ],
                "warnings": packet.dataQualityWarnings,
            ])
        }
    }

    // MARK: get_sleep_trends

    private struct SleepTrendArg: Decodable { let range: String }

    private static var sleepTrends: AnyCoachTool {
        .make(
            name: "get_sleep_trends",
            label: "Reviewing your sleep",
            description: "Summarize sleep duration, score and stages. Use avg_overnight_min for overnight sleep alone.",
            parameters: JSONSchema.object(["range": JSONSchema.enumString(["week", "month", "year"])], required: ["range"]),
            argsType: SleepTrendArg.self
        ) { args, ctx in
            let key = SleepRangeKey(rawValue: args.range) ?? .week
            let summary = SleepService.sleepRange(key, context: ctx.modelContext)
            let valid = SleepInsights.validSessions(summary.sessions)
            let overnight = CoachDataAccess.sleepTotalsByWakingDay(valid.map(\.session), matching: .overnight)
            let stages = SleepInsights.averageStages(valid)
            return .object([
                "range": args.range,
                "expected_nights": summary.expectedNights,
                "nights_tracked": overnight.count,
                "sessions": valid.count,
                "avg_total_min": SleepInsights.averageDuration(valid) as Any,
                "avg_total_min_scope": "all_sessions_by_waking_day",
                "avg_overnight_min": averageSleepMinutes(overnight) as Any,
                "avg_score": SleepInsights.averageScore(valid) as Any,
                "avg_stages_min": stages.map { ["deep": $0.deep, "light": $0.light, "awake": $0.awake] } as Any,
                "note": DataQualityAnalyzer.sleepDecoderNote,
            ])
        }
    }

    private static func averageSleepMinutes(_ totals: [(date: Date, minutes: Int)]) -> Int? {
        guard !totals.isEmpty else { return nil }
        return totals.reduce(0) { $0 + $1.minutes } / totals.count
    }

    // MARK: get_goal_progress

    private static var goalProgress: AnyCoachTool {
        .make(
            name: "get_goal_progress",
            label: "Checking your goals",
            description: "Compare today's metrics and this week's exercise days against the user's goals.",
            parameters: JSONSchema.empty, argsType: NoArgs.self
        ) { _, ctx in
            let s = MetricsService.buildTodaySummary(context: ctx.modelContext)
            let exerciseDays = s.trends.steps7d.filter { $0.value > 0 }.count
            return .object([
                "today": [
                    "steps": s.steps as Any, "steps_goal": s.goals.stepsDaily,
                    "active_minutes": s.activeMinutes as Any, "active_minutes_goal": s.goals.activeMinutesDaily,
                ],
                "week": [
                    "exercise_days": exerciseDays, "exercise_days_goal": s.goals.exerciseDaysWeekly,
                ],
                "sleep_hours_goal": s.goals.sleepHours,
            ])
        }
    }

    // MARK: get_recent_anomalies

    private static var recentAnomalies: AnyCoachTool {
        .make(
            name: "get_recent_anomalies",
            label: "Scanning for anything unusual",
            description: "Detect statistical outliers in steps and resting heart rate over the last ~14 days.",
            parameters: JSONSchema.empty, argsType: NoArgs.self
        ) { _, ctx in
            let end = CoachDataAccess.localDateString(Date())
            let start = CoachDataAccess.localDateString(Calendar.current.date(byAdding: .day, value: -14, to: Date()) ?? Date())
            let steps = CoachDataAccess.dailySeries(metric: .steps, start: start, end: end, context: ctx.modelContext)
            let hr = CoachDataAccess.dailySeries(metric: .hr, start: start, end: end, context: ctx.modelContext)
            return .object([
                "start": start, "end": end,
                "steps_outliers": AnalysisEngine.outliers(steps).map { ["date": $0.date, "value": $0.value, "z": $0.zScore] },
                "hr_outliers": AnalysisEngine.outliers(hr).map { ["date": $0.date, "value": $0.value, "z": $0.zScore] },
            ])
        }
    }

    // MARK: - shared

    private static func encodeStats(_ s: CoachDataAccess.Stats) -> [String: Any] {
        ["count": s.count, "avg": s.avg as Any, "min": s.min as Any, "max": s.max as Any]
    }

    private static func sessionDict(
        _ s: ActivitySession, includeSamples: Bool, includeGps: Bool, context: ModelContext
    ) -> [String: Any] {
        let duration = s.endedAt.map { (($0.timeIntervalSince(s.startedAt) - s.totalPauseSeconds) / 60).rounded(toPlaces: 1) }
        var dict: [String: Any] = [
            "id": s.id.uuidString, "type": s.type, "status": s.status.rawValue,
            "start_time": CoachDataAccess.isoString(s.startedAt),
            "duration_min": duration as Any,
            "distance_km": s.distanceMeters.map { ($0 / 1000).rounded(toPlaces: 2) } as Any,
            "avg_hr": s.avgHeartRate as Any, "max_hr": s.maxHeartRate as Any,
            "avg_spo2": s.avgSpO2 as Any, "notes": s.notes as Any,
            "perceived_effort": s.perceivedEffort as Any,
        ]
        if includeSamples {
            let samples = ActivityRepository.samples(sessionId: s.id, context: context)
            dict["sample_count"] = samples.count
        }
        if includeGps {
            let gps = ActivityRepository.gpsPoints(sessionId: s.id, context: context)
            dict["gps_point_count"] = gps.count
        }
        return dict
    }
}

extension CoachChartMetric {
    static func from(_ s: String) -> CoachChartMetric? {
        switch s {
        case "steps": return .steps
        case "hr": return .hr
        case "spo2": return .spo2
        case "sleep": return .sleep
        case "active_minutes": return .activeMinutes
        case "calories": return .calories
        case "distance": return .distance
        default: return nil
        }
    }
}
