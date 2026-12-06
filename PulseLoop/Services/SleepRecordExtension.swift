import Foundation
import SwiftData

/// Pure and SwiftData-backed helpers for editing or deleting a recorded sleep session,
/// including extending bedtime or wake bounds over time the ring missed (Android PR #130 / #154).
enum SleepRecordExtension {
    static let maxOutwardExtensionMinutes = 120
    private static let minuteSeconds: TimeInterval = 60

    enum LimitReason: Equatable {
        case outwardCap
        case bedtimeBoundary
        case nightBoundary
        case ringMinutes
    }

    struct EditLimits: Equatable {
        let gridOrigin: Date
        let earliestStart: Date
        let earliestStartLimit: LimitReason
        let latestEnd: Date
        let latestEndLimit: LimitReason
        let measuredStart: Date
        let measuredEnd: Date
    }

    struct ClampedPick: Equatable {
        let at: Date
        let limit: LimitReason?
    }

    static func gridCeil(_ t: Date, origin: Date) -> Date {
        let delta = t.timeIntervalSince(origin)
        let steps = ceil(delta / minuteSeconds)
        return origin.addingTimeInterval(steps * minuteSeconds)
    }

    static func gridFloor(_ t: Date, origin: Date) -> Date {
        let delta = t.timeIntervalSince(origin)
        let steps = floor(delta / minuteSeconds)
        return origin.addingTimeInterval(steps * minuteSeconds)
    }

    /// Recomputes a session's `[SleepStageBlock]`s for `[editStart, editEnd]`.
    /// Existing blocks are trimmed to `[start, end]`; extended minutes outside the ring's measured
    /// span are filled with `.light` blocks. Returns `nil` if no measured minutes remain.
    static func editedBlocks(
        blocks: [SleepStageBlock],
        sessionId: UUID,
        gridOrigin: Date,
        editStart: Date,
        editEnd: Date
    ) -> [SleepStageBlock]? {
        let sorted = blocks.sorted { $0.startAt < $1.startAt }
        guard let firstBlock = sorted.first else { return nil }

        let start = gridCeil(editStart, origin: gridOrigin)
        let end = gridFloor(editEnd, origin: gridOrigin)
        guard start < end else { return nil }

        var kept: [SleepStageBlock] = []
        for b in sorted {
            let bEnd = b.startAt.addingTimeInterval(Double(b.durationMinutes) * minuteSeconds)
            let keepStart = max(b.startAt, start)
            let keepEnd = min(bEnd, end)
            let minutes = Int(keepEnd.timeIntervalSince(keepStart) / minuteSeconds)
            if minutes > 0 {
                kept.append(SleepStageBlock(
                    sessionId: sessionId,
                    startAt: keepStart,
                    startMinute: 0,
                    durationMinutes: minutes,
                    stage: b.stage
                ))
            }
        }
        guard !kept.isEmpty else { return nil }

        let measuredStart = firstBlock.startAt
        let measuredEnd = sorted.map {
            $0.startAt.addingTimeInterval(Double($0.durationMinutes) * minuteSeconds)
        }.max() ?? measuredStart

        var result: [SleepStageBlock] = []
        if start < measuredStart {
            let preMinutes = Int(measuredStart.timeIntervalSince(start) / minuteSeconds)
            if preMinutes > 0 {
                result.append(SleepStageBlock(
                    sessionId: sessionId,
                    startAt: start,
                    startMinute: 0,
                    durationMinutes: preMinutes,
                    stage: .light
                ))
            }
        }
        result.append(contentsOf: kept)
        if end > measuredEnd {
            let postMinutes = Int(end.timeIntervalSince(measuredEnd) / minuteSeconds)
            if postMinutes > 0 {
                result.append(SleepStageBlock(
                    sessionId: sessionId,
                    startAt: measuredEnd,
                    startMinute: 0,
                    durationMinutes: postMinutes,
                    stage: .light
                ))
            }
        }

        // Re-key startMinute relative to session start.
        let sessionStart = result.first?.startAt ?? start
        for block in result {
            block.startMinute = max(0, Int(block.startAt.timeIntervalSince(sessionStart) / minuteSeconds))
        }
        return result
    }

    static func nightWindow(wakingDay: Date, calendar: Calendar = .current) -> (start: Date, end: Date) {
        let day = calendar.startOfDay(for: wakingDay)
        let prevDay = calendar.date(byAdding: .day, value: -1, to: day) ?? day
        let start = calendar.date(bySettingHour: 19, minute: 0, second: 0, of: prevDay) ?? prevDay
        let end = calendar.date(bySettingHour: 19, minute: 0, second: 0, of: day) ?? day
        return (start, end)
    }

    static func computeLimits(
        session: SleepSession,
        bedtimeEndAt: Date? = nil,
        calendar: Calendar = .current
    ) -> EditLimits {
        let origin = session.startAt
        let cap = Double(maxOutwardExtensionMinutes) * minuteSeconds
        let window = nightWindow(wakingDay: session.date, calendar: calendar)

        let capStart = gridCeil(session.startAt.addingTimeInterval(-cap), origin: origin)
        let nightStart = gridCeil(window.start, origin: origin)
        let earliestStart: Date
        let earliestWhy: LimitReason
        if capStart >= nightStart {
            earliestStart = min(capStart, session.startAt)
            earliestWhy = .outwardCap
        } else {
            earliestStart = min(nightStart, session.startAt)
            earliestWhy = .nightBoundary
        }

        let outwardEnd = session.endAt.addingTimeInterval(cap)
        let candidateEnd: Date
        let candidateWhy: LimitReason
        if let bedtimeEndAt, bedtimeEndAt > outwardEnd {
            candidateEnd = gridFloor(bedtimeEndAt, origin: origin)
            candidateWhy = .bedtimeBoundary
        } else {
            candidateEnd = gridFloor(outwardEnd, origin: origin)
            candidateWhy = .outwardCap
        }
        let nightEnd = gridFloor(window.end, origin: origin)
        let latestEnd: Date
        let latestWhy: LimitReason
        if candidateEnd <= nightEnd {
            latestEnd = max(candidateEnd, session.endAt)
            latestWhy = candidateWhy
        } else {
            latestEnd = max(nightEnd, session.endAt)
            latestWhy = .nightBoundary
        }

        return EditLimits(
            gridOrigin: origin,
            earliestStart: earliestStart,
            earliestStartLimit: earliestWhy,
            latestEnd: latestEnd,
            latestEndLimit: latestWhy,
            measuredStart: session.startAt,
            measuredEnd: session.endAt
        )
    }

    static func clampStartPick(_ picked: Date, limits: EditLimits) -> ClampedPick {
        let floored = Date(timeIntervalSince1970: floor(picked.timeIntervalSince1970 / minuteSeconds) * minuteSeconds)
        let at = gridCeil(floored, origin: limits.gridOrigin)
        let lastStart = gridFloor(limits.measuredEnd.addingTimeInterval(-minuteSeconds), origin: limits.gridOrigin)
        if at < limits.earliestStart {
            return ClampedPick(at: limits.earliestStart, limit: limits.earliestStartLimit)
        }
        if at > lastStart {
            return ClampedPick(at: lastStart, limit: .ringMinutes)
        }
        return ClampedPick(at: at, limit: nil)
    }

    static func clampEndPick(_ picked: Date, limits: EditLimits) -> ClampedPick {
        let floored = Date(timeIntervalSince1970: floor(picked.timeIntervalSince1970 / minuteSeconds) * minuteSeconds)
        let at = gridCeil(floored, origin: limits.gridOrigin)
        let firstEnd = gridCeil(limits.measuredStart.addingTimeInterval(minuteSeconds), origin: limits.gridOrigin)
        if at > limits.latestEnd {
            return ClampedPick(at: limits.latestEnd, limit: limits.latestEndLimit)
        }
        if at < firstEnd {
            return ClampedPick(at: firstEnd, limit: .ringMinutes)
        }
        return ClampedPick(at: at, limit: nil)
    }

    /// Applies a user-edited bedtime/wake range to `session` and its `SleepStageBlock`s in SwiftData.
    @MainActor
    @discardableResult
    static func applyEdit(
        session: SleepSession,
        newStartAt: Date,
        newEndAt: Date,
        context: ModelContext
    ) -> Bool {
        let existingBlocks = SleepRepository.blocks(sessionId: session.id, context: context)
        let gridOrigin = existingBlocks.first?.startAt ?? session.startAt

        let newBlocks: [SleepStageBlock]
        if existingBlocks.isEmpty {
            let mins = Int(newEndAt.timeIntervalSince(newStartAt) / minuteSeconds)
            guard mins > 0 else { return false }
            newBlocks = [SleepStageBlock(sessionId: session.id, startAt: newStartAt, startMinute: 0, durationMinutes: mins, stage: .light)]
        } else if let edited = editedBlocks(
            blocks: existingBlocks,
            sessionId: session.id,
            gridOrigin: gridOrigin,
            editStart: newStartAt,
            editEnd: newEndAt
        ) {
            newBlocks = edited
        } else {
            return false
        }

        for old in existingBlocks {
            context.delete(old)
        }
        for block in newBlocks {
            context.insert(block)
        }

        let start = newBlocks.first?.startAt ?? newStartAt
        let end = newBlocks.map { $0.startAt.addingTimeInterval(Double($0.durationMinutes) * minuteSeconds) }.max() ?? newEndAt

        session.startAt = start
        session.endAt = end
        session.totalMinutes = max(0, Int(end.timeIntervalSince(start) / minuteSeconds))
        session.isManuallyEdited = true
        session.updatedAt = Date()

        let tempSummary = SleepSummary(
            session: session,
            lightMinutes: newBlocks.filter { $0.stage == .light }.reduce(0) { $0 + $1.durationMinutes },
            deepMinutes: newBlocks.filter { $0.stage == .deep }.reduce(0) { $0 + $1.durationMinutes },
            awakeMinutes: newBlocks.filter { $0.stage == .awake }.reduce(0) { $0 + $1.durationMinutes },
            blocks: newBlocks
        )
        session.score = SleepScore.calculate(tempSummary).score

        try? context.save()
        PulseDataChange.shared.notify()
        return true
    }

    /// Deletes a sleep session and all of its stage blocks.
    @MainActor
    static func deleteSession(_ session: SleepSession, context: ModelContext) {
        let blocks = SleepRepository.blocks(sessionId: session.id, context: context)
        for block in blocks {
            context.delete(block)
        }
        context.delete(session)
        try? context.save()
        PulseDataChange.shared.notify()
    }
}
