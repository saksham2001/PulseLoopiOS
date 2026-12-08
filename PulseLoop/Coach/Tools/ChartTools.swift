import Foundation
import SwiftData

/// `prepare_chart` — builds a ready-to-render `CoachChart` with embedded data.
/// The model copies the returned `chart` object verbatim into the final
/// response's `chart` field (same contract as the web app).
@MainActor
enum ChartTools {
    static var all: [AnyCoachTool] { [prepareChart] }

    private struct Annotation: Decodable { let x: String; let label: String }
    private struct Args: Decodable {
        let chartType: String, title: String, metric: String
        let start: String, end: String, granularity: String, annotations: [Annotation]
        let sleepScope: CoachDataAccess.SleepScope?

        enum CodingKeys: String, CodingKey {
            case chartType = "chart_type", title, metric, start, end, granularity, annotations
            case sleepScope = "sleep_scope"
        }
    }

    struct PreparedChart: Codable {
        let chart: CoachChart
        let pointCount: Int
        let note: String

        enum CodingKeys: String, CodingKey {
            case chart, note
            case pointCount = "point_count"
        }
    }

    private static var prepareChart: AnyCoachTool {
        .make(
            name: "prepare_chart",
            label: "Preparing a chart",
            description: """
                Build a chart with ring data for a metric and date range. Copy the returned chart object verbatim.
                For HR or SpO2 use raw for individual readings, hour for hourly averages, or day for daily averages.
                Sleep uses waking days. Set sleep_scope to overnight, daytime, or all. Null defaults to overnight.
                Use sleep_stage only with the sleep metric. It uses the most recent session in scope.
                Set sleep_scope to null for other metrics.
                """,
            parameters: JSONSchema.object([
                "chart_type": JSONSchema.enumString(["line", "bar", "dot", "sleep_stage", "sparkline"]),
                "title": JSONSchema.string,
                "metric": JSONSchema.enumString(["steps", "hr", "spo2", "sleep", "active_minutes", "calories", "distance"]),
                "start": JSONSchema.string,
                "end": JSONSchema.string,
                "granularity": JSONSchema.enumString(["raw", "hour", "day"]),
                "sleep_scope": CoachDataAccess.SleepScope.schema,
                "annotations": JSONSchema.array(JSONSchema.object(
                    ["x": JSONSchema.string, "label": JSONSchema.string], required: ["x", "label"]
                )),
            ], required: ["chart_type", "title", "metric", "start", "end", "granularity", "sleep_scope", "annotations"]),
            argsType: Args.self
        ) { args, ctx in
            guard let chartType = CoachChartType(rawValue: args.chartType) else {
                return .error("unknown chart_type '\(args.chartType)'")
            }
            guard let metric = CoachChartMetric.from(args.metric) else {
                return .error("unknown metric '\(args.metric)'")
            }
            guard chartType != .sleepStage || metric == .sleep else {
                return .error("sleep_stage requires the sleep metric")
            }

            let sleepScope = args.sleepScope ?? .overnight
            let points: [CoachChartPoint]
            if chartType == .sleepStage {
                points = sleepStagePoints(start: args.start, end: args.end, scope: sleepScope, context: ctx.modelContext)
            } else {
                points = CoachDataAccess.seriesPoints(
                    metric: metric, start: args.start, end: args.end, granularity: args.granularity,
                    sleepScope: sleepScope, context: ctx.modelContext
                ).map { CoachChartPoint(x: $0.x, y: $0.y, series: nil) }
            }

            let chart = CoachChart(
                chartType: chartType,
                title: args.title,
                metric: metric,
                range: CoachChartRange(start: args.start, end: args.end),
                data: points,
                annotations: args.annotations.map { CoachChartAnnotation(x: $0.x, label: $0.label) }
            )
            return ToolResult.encoding(PreparedChart(
                chart: chart, pointCount: points.count,
                note: "Use this chart verbatim. An empty series cannot be plotted. A single observation cannot establish a trend."
            ))
        }
    }

    private static func sleepStagePoints(
        start: String, end: String, scope: CoachDataAccess.SleepScope, context: ModelContext
    ) -> [CoachChartPoint] {
        let sessions = CoachDataAccess.sleepSessions(start: start, end: end, context: context)
        guard let session = CoachDataAccess.sleepSessions(sessions, matching: scope).last else { return [] }
        return SleepRepository.blocks(sessionId: session.id, context: context)
            .sorted { $0.startMinute < $1.startMinute }
            .map { CoachChartPoint(x: String($0.startMinute), y: Double($0.durationMinutes), series: $0.stage.rawValue) }
    }
}
