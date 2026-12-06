import Foundation

/// Formats activity step-bucket time ranges and vital-reading timestamps (with seconds for live
/// sub-minute heart rate readings), matching Android PR #154.
enum ReadingsTimeFormatter {
    static func bucketRange(
        timestamp: Date,
        durationMinutes: Int?,
        locale: Locale = .current
    ) -> String {
        let start = shortTime(timestamp, locale: locale)
        guard let durationMinutes, durationMinutes > 0 else {
            return start
        }
        let endDate = timestamp.addingTimeInterval(Double(durationMinutes) * 60)
        return "\(start) – \(shortTime(endDate, locale: locale))"
    }

    static func hasSubMinuteReadings(_ timestamps: [Date]) -> Bool {
        var seenMinutes: Set<Int> = []
        for ts in timestamps {
            let minuteBucket = Int(floor(ts.timeIntervalSince1970 / 60))
            if !seenMinutes.insert(minuteBucket).inserted {
                return true
            }
        }
        return false
    }

    static func readingTimestamp(
        _ date: Date,
        showSeconds: Bool,
        locale: Locale = .current
    ) -> String {
        if showSeconds {
            return date.formatted(Date.FormatStyle(date: .omitted, time: .standard).locale(locale))
        }
        return shortTime(date, locale: locale)
    }

    private static func shortTime(_ date: Date, locale: Locale) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(locale))
    }
}
