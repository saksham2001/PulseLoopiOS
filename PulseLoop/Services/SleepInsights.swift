import Foundation

/// Range-aware sleep scoring + interpretation, ported 1:1 from the web app's
/// `frontend/src/lib/sleepScore.ts` and `frontend/src/lib/sleep.ts`.
///
/// All logic is pure and data-honest: missing nights are never treated as zero,
/// averages are taken over valid nights only, and nothing falls back to a stale
/// prior night.

// MARK: - Sleep score

enum SleepQualityLabel: String {
    case excellent = "Excellent"
    case good = "Good"
    case fair = "Fair"
    case needsWork = "Needs work"
}

struct SleepScoreResult {
    let score: Int
    let label: SleepQualityLabel
    let deepPct: Int
    let lightPct: Int
    /// nil when there is no usable awake signal.
    let awakePct: Int?
}

enum SleepScore {
    private static func clamp(_ value: Double, _ lo: Double, _ hi: Double) -> Double {
        min(hi, max(lo, value))
    }

    private static func bandScore(
        _ value: Double,
        idealLow: Double, idealHigh: Double,
        softLow: Double, softHigh: Double,
        hardLow: Double, hardHigh: Double,
        points: Double
    ) -> Double {
        guard value.isFinite else { return 0 }
        if value >= idealLow && value <= idealHigh { return points }
        if value < idealLow && value >= softLow {
            return points * (0.65 + 0.35 * ((value - softLow) / (idealLow - softLow)))
        }
        if value > idealHigh && value <= softHigh {
            return points * (0.65 + 0.35 * ((softHigh - value) / (softHigh - idealHigh)))
        }
        if value < softLow {
            return points * 0.65 * clamp((value - hardLow) / (softLow - hardLow), 0, 1)
        }
        return points * 0.65 * clamp((hardHigh - value) / (hardHigh - softHigh), 0, 1)
    }

    private static func awakeScore(_ awakePct: Double?, points: Double) -> Double {
        guard let awakePct, awakePct.isFinite else { return points * 0.55 }
        if awakePct <= 10 { return points }
        if awakePct <= 20 { return points * (1 - 0.65 * ((awakePct - 10) / 10)) }
        return points * 0.35 * clamp((35 - awakePct) / 15, 0, 1)
    }

    static func qualityLabel(_ score: Int) -> SleepQualityLabel {
        if score >= 85 { return .excellent }
        if score >= 70 { return .good }
        if score >= 55 { return .fair }
        return .needsWork
    }

    static func calculate(_ sleep: SleepSummary) -> SleepScoreResult {
        let total = sleep.session.totalMinutes > 0 ? Double(sleep.session.totalMinutes) : 0
        let deep = Double(max(0, sleep.deepMinutes))
        let light = Double(max(0, sleep.lightMinutes))
        let awake = Double(max(0, sleep.awakeMinutes))
        let coveredStageMin = sleep.blocks.reduce(0.0) { sum, block in
            switch block.stage {
            case .deep, .light, .awake: return sum + Double(max(0, block.durationMinutes))
            default: return sum
            }
        }
        let hasAwakeSignal =
            sleep.blocks.contains { $0.stage == .awake } ||
            awake > 0 ||
            (total > 0 && coveredStageMin >= total * 0.95)

        let totalHours = total / 60
        let deepPct = total > 0 ? (deep / total) * 100 : 0
        let lightPct = total > 0 ? (light / total) * 100 : 0
        let awakePct: Double? = (total > 0 && hasAwakeSignal) ? (awake / total) * 100 : nil

        let duration = bandScore(totalHours, idealLow: 7.5, idealHigh: 8.5, softLow: 6, softHigh: 9.5, hardLow: 3, hardHigh: 12, points: 35)
        let deepScore = bandScore(deepPct, idealLow: 13, idealHigh: 23, softLow: 5, softHigh: 35, hardLow: 0, hardHigh: 45, points: 30)
        let lightScore = bandScore(lightPct, idealLow: 50, idealHigh: 60, softLow: 35, softHigh: 75, hardLow: 20, hardHigh: 90, points: 20)
        let awakeSub = awakeScore(awakePct, points: 15)
        let score = Int(clamp((duration + deepScore + lightScore + awakeSub).rounded(), 0, 100))

        return SleepScoreResult(
            score: score,
            label: qualityLabel(score),
            deepPct: Int(deepPct.rounded()),
            lightPct: Int(lightPct.rounded()),
            awakePct: awakePct.map { Int($0.rounded()) }
        )
    }
}

// MARK: - Formatting

enum SleepFormat {
    static func duration(_ minutes: Int?) -> String {
        guard let minutes, minutes >= 0 else { return "—" }
        let h = minutes / 60
        let m = minutes % 60
        if h <= 0 { return String(localized: "\(m)m") }
        return String(localized: "\(h)h \(String(format: "%02d", m))m")
    }

    private static let clockTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("jmm")
        return f
    }()

    static func clockTime(_ date: Date) -> String {
        clockTimeFormatter.string(from: date)
    }
}

// MARK: - Coach interpretation

struct SleepCoach {
    let headline: String
    let body: String
    let chips: [String]
}

struct SleepNoDataState {
    let label: String
    let value: String
    let support: String
}

enum SleepInsights {
    static let rangeHeroLabel: [SleepRangeKey: String] = [
        .day: String(localized: "Last Sleep"),
        .week: String(localized: "AVG Weekly Sleep"),
        .month: String(localized: "AVG Monthly Sleep"),
        .year: String(localized: "AVG Yearly Sleep")
    ]

    private static let minAggNights = 2

    static func validSessions(_ sessions: [SleepSummary]) -> [SleepSummary] {
        sessions.filter { $0.session.totalMinutes > 0 }
    }

    /// Collapse each calendar (waking) day's sessions into ONE combined `SleepSummary` so
    /// that a main night plus daytime naps count as a single tracked day for aggregate math.
    ///
    /// Pure and deterministic. Days with exactly one session pass through unchanged. For days
    /// with multiple sessions, stage minutes are summed, blocks are concatenated (sorted by
    /// `startAt`), and a combined detached `SleepSession` carries the day's start-of-day date,
    /// earliest `startAt`, latest `endAt`, the SUM of `totalMinutes` (total time asleep across
    /// the day, not the wall-clock span), and a duration-weighted average of non-nil scores.
    /// The result is sorted by session date.
    static func collapseByDay(_ sessions: [SleepSummary]) -> [SleepSummary] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: sessions) { calendar.startOfDay(for: $0.session.date) }

        var collapsed: [SleepSummary] = []
        collapsed.reserveCapacity(grouped.count)

        for (day, daySessions) in grouped {
            guard daySessions.count > 1 else {
                if let only = daySessions.first { collapsed.append(only) }
                continue
            }

            let lightMinutes = daySessions.reduce(0) { $0 + $1.lightMinutes }
            let deepMinutes = daySessions.reduce(0) { $0 + $1.deepMinutes }
            let awakeMinutes = daySessions.reduce(0) { $0 + $1.awakeMinutes }
            let blocks = daySessions.flatMap { $0.blocks }.sorted { $0.startAt < $1.startAt }

            let totalMinutes = daySessions.reduce(0) { $0 + $1.session.totalMinutes }
            let startAt = daySessions.map { $0.session.startAt }.min() ?? day
            let endAt = daySessions.map { $0.session.endAt }.max() ?? day

            let scored = daySessions.compactMap { s -> (score: Int, weight: Int)? in
                guard let score = s.session.score else { return nil }
                return (score, max(0, s.session.totalMinutes))
            }
            let combinedScore: Int?
            let totalWeight = scored.reduce(0) { $0 + $1.weight }
            if scored.isEmpty {
                combinedScore = nil
            } else if totalWeight > 0 {
                let weightedSum = scored.reduce(0.0) { $0 + Double($1.score) * Double($1.weight) }
                combinedScore = Int((weightedSum / Double(totalWeight)).rounded())
            } else {
                // All contributing sessions have zero duration; fall back to a plain average.
                let plainSum = scored.reduce(0) { $0 + $1.score }
                combinedScore = Int((Double(plainSum) / Double(scored.count)).rounded())
            }

            let combinedSession = SleepSession(
                date: day,
                startAt: startAt,
                endAt: endAt,
                totalMinutes: totalMinutes,
                score: combinedScore
            )

            collapsed.append(SleepSummary(
                session: combinedSession,
                lightMinutes: lightMinutes,
                deepMinutes: deepMinutes,
                awakeMinutes: awakeMinutes,
                blocks: blocks
            ))
        }

        return collapsed.sorted { $0.session.date < $1.session.date }
    }

    static func averageDuration(_ valid: [SleepSummary]) -> Int? {
        let valid = collapseByDay(valid)
        guard !valid.isEmpty else { return nil }
        return valid.reduce(0) { $0 + $1.session.totalMinutes } / valid.count
    }

    static func averageScore(_ valid: [SleepSummary]) -> Int? {
        let valid = collapseByDay(valid)
        guard !valid.isEmpty else { return nil }
        let total = valid.reduce(0) { $0 + SleepScore.calculate($1).score }
        return Int((Double(total) / Double(valid.count)).rounded())
    }

    static func averageStages(_ valid: [SleepSummary]) -> (deep: Int, light: Int, awake: Int)? {
        let valid = collapseByDay(valid)
        guard !valid.isEmpty else { return nil }
        let deep = valid.reduce(0) { $0 + $1.deepMinutes } / valid.count
        let light = valid.reduce(0) { $0 + $1.lightMinutes } / valid.count
        let awake = valid.reduce(0) { $0 + $1.awakeMinutes } / valid.count
        return (deep, light, awake)
    }

    /// Population standard deviation of nightly durations (minutes).
    private static func durationConsistency(_ valid: [SleepSummary]) -> Double? {
        // Collapse naps into their day first so the variance is computed over the same
        // per-day population that `averageDuration` produces the mean from (a nap counted
        // as its own point against the collapsed mean spuriously inflated the SD).
        let valid = collapseByDay(valid)
        guard valid.count >= 2, let avg = averageDuration(valid) else { return nil }
        let variance = valid.reduce(0.0) { $0 + pow(Double($1.session.totalMinutes - avg), 2) } / Double(valid.count)
        return sqrt(variance)
    }

    private static func nightsTrackedChip(_ valid: Int, _ expected: Int) -> String {
        String(localized: "\(valid) of \(expected) tracked")
    }

    private static func goalDeltaChip(_ avgMin: Int, _ goalMin: Int?) -> String? {
        guard let goalMin else { return nil }
        let delta = avgMin - goalMin
        if abs(delta) <= 20 { return String(localized: "On target") }
        return delta < 0 ? String(localized: "Below goal") : String(localized: "Above goal")
    }

    private static func consistencyChip(_ valid: [SleepSummary]) -> String? {
        guard let sd = durationConsistency(valid) else { return nil }
        if sd <= 40 { return String(localized: "Consistent") }
        if sd >= 80 { return String(localized: "Variable nights") }
        return nil
    }

    /// Day view with a real session.
    static func dayCoach(_ sleep: SleepSummary, score: Int, awakePct: Int?, deepPct: Int, activitySteps: Int?) -> SleepCoach {
        var chips: [String] = []
        if sleep.session.totalMinutes >= 420 && sleep.session.totalMinutes <= 540 { chips.append(String(localized: "Good duration")) }
        if deepPct >= 13 && deepPct <= 23 { chips.append(String(localized: "Deep sleep balanced")) }
        else if deepPct > 23 { chips.append(String(localized: "Deep sleep strong")) }
        if let awakePct, awakePct <= 10 { chips.append(String(localized: "Awake time low")) }

        if score >= 85 {
            let body = (activitySteps ?? 0) > 5000
                ? String(localized: """
                    Looks like a strong night after a more active day. Your duration was solid and \
                    deep sleep made up a healthy part of the night, which kept the score high.
                    """)
                : String(localized: """
                    Your sleep duration and stage balance were strong. Deep sleep \
                    looked supportive, which helped keep the overall score high.
                    """)
            return SleepCoach(headline: String(localized: "Strong recovery signal"), body: body,
                chips: Array((chips.isEmpty ? [String(localized: "Excellent")] : chips).prefix(3)))
        }
        if let awakePct, awakePct > 15 {
            return SleepCoach(
                headline: String(localized: "Good sleep, with some restlessness"),
                body: String(localized: """
                    You slept long enough, but awake time was a bit elevated. If this repeats, \
                    look at late caffeine, alcohol, temperature, or stress near bedtime.
                    """),
                chips: Array(([String(localized: "Awake time elevated")] + chips).prefix(3))
            )
        }
        if sleep.session.totalMinutes < 390 {
            return SleepCoach(
                headline: String(localized: "Duration held the score back"),
                body: String(localized: """
                    The stage mix was useful, but total sleep time was short for a full recovery \
                    window. A slightly earlier wind-down would likely improve tomorrow's score.
                    """),
                chips: Array(([String(localized: "Short duration")] + chips).prefix(3))
            )
        }
        return SleepCoach(
            headline: String(localized: "Solid night overall"),
            body: String(localized:
                """
                Your sleep was in a workable range, with the score shaped mostly by duration and stage \
                balance. Deep and light sleep were readable enough to give a useful recovery snapshot.
                """
            ),
            chips: Array((chips.isEmpty ? [String(localized: "Good")] : chips).prefix(3))
        )
    }

    static func aggregateCoach(range: SleepRangeKey, sessions: [SleepSummary], expectedNights: Int, goalMin: Int?) -> SleepCoach {
        // Collapse naps into their day so "N nights tracked" counts distinct nights, matching the
        // collapsed average this copy sits next to (a night + 2 naps is 1 night, not 3).
        let valid = collapseByDay(validSessions(sessions))
        let avgMin = averageDuration(valid)
        let periodWord = range == .week ? "week" : range == .month ? "month" : "year"

        if valid.count < minAggNights {
            let nightWord = valid.count == 1 ? "night" : "nights"
            return SleepCoach(
                headline: "Not enough \(periodWord) data yet",
                body: "I only have \(valid.count) tracked \(nightWord) for this \(periodWord). Wear the ring overnight for a few more nights and I'll build a reliable \(periodWord)ly picture.",
                chips: [nightsTrackedChip(valid.count, expectedNights)]
            )
        }

        var chips = [nightsTrackedChip(valid.count, expectedNights)]
        if let avgMin, let goalChip = goalDeltaChip(avgMin, goalMin) { chips.append(goalChip) }
        if let consist = consistencyChip(valid) { chips.append(consist) }
        chips = Array(chips.prefix(3))

        let avgText = SleepFormat.duration(avgMin)
        let coveragePhrase = "\(valid.count) of \(expectedNights) nights tracked"

        switch range {
        case .week:
            let incomplete = valid.count < expectedNights
            let missing = expectedNights - valid.count
            let missingWord = missing == 1 ? "night" : "nights"
            let body = incomplete
                ? "You averaged \(avgText) across \(valid.count) tracked nights this week. That's a useful read, but \(missing) missing \(missingWord) mean the trend is still incomplete."
                : "You averaged \(avgText) across the full week. Your nights were tracked consistently, so this is a dependable picture of where your sleep sits right now."
            return SleepCoach(headline: String(localized: "Your week at a glance"), body: body, chips: chips)
        case .month:
            let sparse = Double(valid.count) < Double(expectedNights) * 0.5
            let body = sparse
                ? "Your monthly average is \(avgText), but coverage is low (\(coveragePhrase)), so I'd treat that number cautiously. More nights tracked will sharpen the trend."
                : "Your monthly average is \(avgText) across \(coveragePhrase). The biggest lever is consistency — a few short nights move this number more than any single great one."
            return SleepCoach(headline: String(localized: "Your month in sleep"), body: body, chips: chips)
        default:
            return SleepCoach(
                headline: String(localized: "Your long-term sleep trend"),
                // swiftlint:disable:next line_length
                body: "Across the year your tracked average is \(avgText) over \(valid.count) nights. The long-term trend is still forming — as more months fill in, I'll be able to compare seasonal changes and consistency.",
                chips: chips
            )
        }
    }

    static func noDataState(_ range: SleepRangeKey) -> SleepNoDataState {
        switch range {
        case .day:
            return SleepNoDataState(
                label: String(localized: "Last Sleep"),
                value: String(localized: "No sleep captured last night"),
                support: String(localized: "Wear your ring overnight so PulseLoop can track your next night.")
            )
        case .week:
            return SleepNoDataState(
                label: String(localized: "Weekly Sleep"),
                value: String(localized: "Not enough weekly data"),
                support: String(localized: "Wear your ring overnight for a few nights to build a weekly view.")
            )
        case .month:
            return SleepNoDataState(
                label: String(localized: "Monthly Sleep"),
                value: String(localized: "Not enough monthly data"),
                support: String(localized: "Track more nights this month to see a monthly average.")
            )
        case .year:
            return SleepNoDataState(
                label: String(localized: "Yearly Sleep"),
                value: String(localized: "Not enough yearly data"),
                support: String(localized: "Long-term insights appear as more nights are tracked.")
            )
        }
    }
}

// MARK: - Histogram bar builders (night axis / month buckets)

extension SleepInsights {
    /// One bar per expected night between `start` and `end` (inclusive), each
    /// carrying its session's duration/score or nil for an untracked night.
    static func buildNightAxis(start: Date, end: Date, sessions: [SleepSummary], range: SleepRangeKey) -> [SleepBar] {
        let calendar = Calendar.current
        // Collapse each waking day's sessions (main night + naps) into one before mapping, so a
        // day is represented by its combined summary rather than an arbitrary first session.
        let sessions = collapseByDay(sessions)
        let byDate: [Date: SleepSummary] = Dictionary(
            sessions.map { (calendar.startOfDay(for: $0.session.date), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var bars: [SleepBar] = []
        var cursor = calendar.startOfDay(for: start)
        let last = calendar.startOfDay(for: end)
        let weekday = DateFormatter()
        weekday.dateFormat = "EEEEE" // narrow weekday letter
        while cursor <= last {
            let session = byDate[cursor]
            let present = (session?.session.totalMinutes ?? 0) > 0
            let label = range == .week
                ? weekday.string(from: cursor)
                : "\(calendar.component(.day, from: cursor))"
            bars.append(SleepBar(
                label: label,
                durationMin: present ? session?.session.totalMinutes : nil,
                score: present ? session.map { SleepScore.calculate($0).score } : nil,
                present: present
            ))
            cursor = calendar.date(byAdding: .day, value: 1, to: cursor) ?? last.addingTimeInterval(86_400)
        }
        return bars
    }

    /// Twelve trailing monthly buckets ending at `end`, each averaged over its valid nights.
    static func buildMonthBuckets(end: Date, sessions: [SleepSummary]) -> [SleepBar] {
        var calendar = Calendar.current
        calendar.timeZone = .current
        // Collapse naps into their waking day before bucketing so each day counts once per month.
        let valid = collapseByDay(validSessions(sessions))
        var byMonth: [String: [SleepSummary]] = [:]
        for session in valid {
            let comps = calendar.dateComponents([.year, .month], from: session.session.date)
            let key = "\(comps.year ?? 0)-\(comps.month ?? 0)"
            byMonth[key, default: []].append(session)
        }
        let monthAbbrev = DateFormatter()
        monthAbbrev.dateFormat = "MMM"
        var bars: [SleepBar] = []
        for i in stride(from: 11, through: 0, by: -1) {
            guard let monthDate = calendar.date(byAdding: .month, value: -i, to: end) else { continue }
            let comps = calendar.dateComponents([.year, .month], from: monthDate)
            let key = "\(comps.year ?? 0)-\(comps.month ?? 0)"
            let monthSessions = byMonth[key] ?? []
            let avg = averageDuration(monthSessions)
            bars.append(SleepBar(
                label: monthAbbrev.string(from: monthDate),
                durationMin: avg,
                score: averageScore(monthSessions),
                present: !monthSessions.isEmpty
            ))
        }
        return bars
    }
}
