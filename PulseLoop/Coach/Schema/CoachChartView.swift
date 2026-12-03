import SwiftUI
import Charts

/// Renders the points embedded by `prepare_chart`. Dates and times use their
/// actual spacing when available, with a break in each line at missing days.
/// Sleep stages use the same hypnogram as the Sleep page.
struct CoachChartView: View {
    let chart: CoachChart
    var height: CGFloat = 170

    private var color: Color {
        switch chart.metric {
        case .steps: return PulseColors.steps
        case .hr: return PulseColors.heartRate
        case .spo2: return PulseColors.spo2
        case .sleep: return PulseColors.sleep
        case .activeMinutes: return PulseColors.accent
        case .calories: return PulseColors.calories
        case .distance: return PulseColors.distance
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(chart.title)
                    .font(PulseFont.caption)
                    .foregroundStyle(PulseColors.textSecondary)
                if !chart.data.isEmpty && chart.chartType != .sleepStage {
                    Spacer(minLength: 8)
                    Text(unit)
                        .font(PulseFont.caption2)
                        .foregroundStyle(PulseColors.textMuted)
                }
            }

            if chart.data.isEmpty {
                Text("No data to plot for this range.")
                    .font(PulseFont.caption.weight(.regular))
                    .foregroundStyle(PulseColors.textMuted)
                    .frame(maxWidth: .infinity, minHeight: 60, alignment: .center)
            } else if chart.chartType == .sleepStage {
                sleepHypnogram
            } else {
                plot.frame(height: height)
            }

            if !chart.annotations.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(chart.annotations) { a in
                        Text("• \(a.label)")
                            .font(PulseFont.caption2.weight(.regular))
                            .foregroundStyle(PulseColors.textMuted)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Solid card fill, not glass: this chart card renders inside the assistant bubble's
        // glass, and glass can't sample glass (renders flat). A card fill + hairline keeps it
        // reading as a distinct raised surface.
        .background(PulseColors.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
        )
    }

    // MARK: - Standard plot (line / dot / bar / sparkline)

    private var unit: String {
        switch chart.metric {
        case .steps: return "steps"
        case .hr: return "bpm"
        case .spo2: return "%"
        case .sleep, .activeMinutes: return "min"
        case .calories: return "kcal"
        case .distance: return "km"
        }
    }

    private var plot: some View {
        let points = Self.plotPoints(chart.data, calendar: .current)
        let counts = Dictionary(grouping: points, by: \.segment).mapValues(\.count)
        let ticks = tickLabels(for: points)
        let showAxes = chart.chartType != .sparkline || points.count == 1
        let isLine = chart.chartType == .line || chart.chartType == .sparkline

        return Chart(points) { point in
            let x = PlottableValue.value("Date or time", point.x)
            let y = PlottableValue.value(unit, point.y)
            let hasLine = isLine && (counts[point.segment] ?? 0) > 1

            if chart.chartType == .bar && points.count > 1 {
                BarMark(x: x, y: y, width: .fixed(min(26, 150 / CGFloat(points.count))), stacking: .unstacked)
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
                    .foregroundStyle(color.opacity(0.85))
            } else {
                if hasLine {
                    LineMark(x: x, y: y, series: .value("Sequence", point.segment))
                        .interpolationMethod(.linear)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                        .foregroundStyle(color)
                }
                if !hasLine || (chart.chartType == .line && points.count <= 8) {
                    PointMark(x: x, y: y)
                        .symbolSize(hasLine ? 20 : 34)
                        .foregroundStyle(color)
                }
            }
        }
        .chartXScale(range: .plotDimension(padding: 16))
        .chartYScale(domain: yDomain)
        .chartXAxis {
            if showAxes {
                AxisMarks(preset: .aligned, values: ticks.keys.sorted()) { value in
                    if let x = value.as(Double.self), let label = ticks[x] {
                        AxisTick().foregroundStyle(PulseColors.borderSubtle)
                        AxisValueLabel(
                            label, centered: false, anchor: .top,
                            collisionResolution: .greedy, offsetsMarks: false, horizontalSpacing: 0
                        )
                            .font(PulseFont.nano.weight(.regular))
                            .foregroundStyle(PulseColors.textMuted)
                    }
                }
            }
        }
        .chartYAxis {
            if showAxes {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine().foregroundStyle(PulseColors.borderSubtle)
                    if let number = value.as(Double.self) {
                        AxisValueLabel {
                            Text(number.formatted(.number.precision(.fractionLength(0...2))))
                                .font(PulseFont.nano.weight(.regular))
                                .foregroundStyle(PulseColors.textMuted)
                        }
                    }
                }
            }
        }
    }

    struct PlotPoint: Identifiable {
        let id: Int
        let x: Double
        let y: Double
        let label: String
        let segment: Int
    }

    static func plotPoints(_ data: [CoachChartPoint], calendar: Calendar) -> [PlotPoint] {
        let day = dateParser("yyyy-MM-dd", calendar: calendar)
        let hour = dateParser("yyyy-MM-dd HH:mm", calendar: calendar)
        let iso = ISO8601DateFormatter()
        let dailyDates = data.compactMap { day.date(from: $0.x) }
        let hourlyDates = data.compactMap { hour.date(from: $0.x) }
        let isDaily = dailyDates.count == data.count
        let isHourly = hourlyDates.count == data.count
        let dates: [Date]
        if isDaily {
            dates = dailyDates
        } else if isHourly {
            dates = hourlyDates
        } else {
            dates = data.compactMap { iso.date(from: $0.x) }
        }
        guard dates.count == data.count, let first = dates.min(), let last = dates.max() else {
            return data.enumerated().map { index, point in
                // Older chart payloads can contain labels without a time scale.
                PlotPoint(id: index, x: Double(index), y: point.y, label: point.x, segment: index)
            }
        }

        let labels = DateFormatter()
        labels.timeZone = calendar.timeZone
        if isDaily {
            labels.setLocalizedDateFormatFromTemplate("MMMd")
        } else if calendar.isDate(first, inSameDayAs: last) {
            labels.timeStyle = !isHourly && last.timeIntervalSince(first) < 60 ? .medium : .short
        } else {
            labels.setLocalizedDateFormatFromTemplate("MMMdhm")
        }

        let ordered = dates.indices.sorted { dates[$0] < dates[$1] }
        var previous = first
        var segment = 0
        return ordered.map { index in
            let date = dates[index]
            let previousDay = calendar.startOfDay(for: previous)
            let currentDay = calendar.startOfDay(for: date)
            let dayGap = calendar.dateComponents([.day], from: previousDay, to: currentDay).day ?? 0
            if dayGap > 1 || (isHourly && date.timeIntervalSince(previous) > 3600) { segment += 1 }
            previous = date
            return PlotPoint(
                id: index, x: date.timeIntervalSince(first), y: data[index].y,
                label: labels.string(from: date), segment: segment
            )
        }
    }

    private static func dateParser(_ format: String, calendar: Calendar) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = format
        return formatter
    }

    private func tickLabels(for points: [PlotPoint]) -> [Double: String] {
        guard let first = points.first, let last = points.last else { return [:] }
        guard first.x != last.x else { return [first.x: first.label] }
        // Choose observed ticks near evenly spaced positions. A dense cluster
        // of readings shouldn't crowd out the rest of the time scale.
        return (0...3).reduce(into: [:]) { labels, index in
            let target = first.x + (last.x - first.x) * Double(index) / 3
            if let point = points.min(by: { abs($0.x - target) < abs($1.x - target) }) {
                labels[point.x] = point.label
            }
        }
    }

    private var yDomain: ClosedRange<Double> {
        CoachChartView.yDomain(values: chart.data.map(\.y), chartType: chart.chartType, metric: chart.metric)
    }

    /// Data-hugging y-domain. Magnitude bars stay 0-based; trends pad around the
    /// data; hr/spo2 always autoscale (a 0 baseline is meaningless for them) and
    /// spo2 is clamped to ≤100. Pure + static so it can be unit-tested.
    static func yDomain(values: [Double], chartType: CoachChartType, metric: CoachChartMetric) -> ClosedRange<Double> {
        guard let lo = values.min(), let hi = values.max() else { return 0...1 }

        let magnitudeBar = chartType == .bar
            && [.steps, .calories, .distance, .activeMinutes, .sleep].contains(metric)

        let range: ClosedRange<Double>
        if lo == hi {
            let pad = Swift.max(abs(lo) * 0.1, 1)
            range = (magnitudeBar ? 0 : lo - pad)...(hi + pad)
        } else if magnitudeBar {
            range = 0...(hi * 1.15)
        } else {
            let pad = Swift.max((hi - lo) * 0.15, hi * 0.02, 1)
            range = (lo - pad)...(hi + pad)
        }

        guard metric == .spo2 else { return range }
        let upper = Swift.min(range.upperBound, 100)
        return range.lowerBound...Swift.max(upper, range.lowerBound + 1)
    }

    // MARK: - Sleep hypnogram (reuses the Sleep page component)

    private var sleepHypnogram: some View {
        let blocks = chart.data.compactMap { point -> SleepStageBlock? in
            guard let stage = SleepStage(rawValue: point.series ?? ""), let start = Int(point.x) else { return nil }
            return SleepStageBlock(
                sessionId: UUID(), startAt: Date(),
                startMinute: start, durationMinutes: Int(point.y), stage: stage
            )
        }
        let total = blocks.map { $0.startMinute + $0.durationMinutes }.max() ?? 0
        return Group {
            if blocks.isEmpty || total == 0 {
                Text("No sleep stages to plot.")
                    .font(PulseFont.caption.weight(.regular)).foregroundStyle(PulseColors.textMuted)
                    .frame(maxWidth: .infinity, minHeight: 60, alignment: .center)
            } else {
                SleepHypnogramView(blocks: blocks, totalMin: total, startTs: nil, height: height + 30)
            }
        }
    }
}
