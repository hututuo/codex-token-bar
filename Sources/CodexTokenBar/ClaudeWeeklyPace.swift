import Foundation

/// A pacing estimate based on the currently observed Claude weekly quota.
/// Claude exposes percentage limits rather than a count of usable sessions, so
/// one full five-hour window is represented by a configurable weekly percentage.
struct ClaudeWeeklyPacePlan: Equatable, Sendable {
    enum Pace: Equatable, Sendable {
        case ahead
        case onTrack
        case behind
    }

    static let defaultFullWindowPercent = 12.0
    static let weeklyCycleDuration: TimeInterval = 7 * 24 * 60 * 60
    static let earlyFinishLeadTime: TimeInterval = 24 * 60 * 60

    /// A short window is independent of the weekly plan and may be idle.
    let activeFiveHourWindow: ClaudeLocalQuota.Window?
    let weeklyUsedPercent: Double
    let weeklyResetsAt: Date
    let fullWindowPercent: Double
    let remainingWeeklyPercent: Double
    let remainingFullWindows: Double
    let roundedRemainingFullWindows: Int
    let timeUntilWeeklyReset: TimeInterval
    let targetWeeklyUsedPercent: Double
    /// Positive means actual use trails the target; negative means it is ahead.
    let targetGapPercent: Double
    let targetGapFullWindows: Double
    let pace: Pace
    let suggestedAdditionalWindowsToday: Int
    let requiredWindowsPerDayUntilTarget: Double?

    init?(snapshot: ClaudeLocalQuota, now: Date = Date(), fullWindowPercent: Double = Self.defaultFullWindowPercent) {
        guard snapshot.state == "available",
              let weekly = snapshot.sevenDay, let weeklyReset = weekly.resetsAt,
              (0...100).contains(weekly.usedPercent),
              fullWindowPercent.isFinite, (0.1...100).contains(fullWindowPercent),
              weeklyReset > now else { return nil }

        let remaining = max(0, 100 - weekly.usedPercent)
        let remainingWindows = remaining / fullWindowPercent
        let deadline = weeklyReset.addingTimeInterval(-Self.earlyFinishLeadTime)
        let cycleStart = weeklyReset.addingTimeInterval(-Self.weeklyCycleDuration)
        let targetDuration = Self.weeklyCycleDuration - Self.earlyFinishLeadTime
        let targetElapsed = min(targetDuration, max(0, now.timeIntervalSince(cycleStart)))
        let targetUsed = min(100, max(0, targetElapsed / targetDuration * 100))
        let gap = targetUsed - weekly.usedPercent
        let gapWindows = gap / fullWindowPercent
        let tolerance = fullWindowPercent / 2

        if let fiveHour = snapshot.fiveHour, let reset = fiveHour.resetsAt,
           (0...100).contains(fiveHour.usedPercent), reset > now {
            self.activeFiveHourWindow = fiveHour
        } else {
            self.activeFiveHourWindow = nil
        }
        self.weeklyUsedPercent = weekly.usedPercent
        self.weeklyResetsAt = weeklyReset
        self.fullWindowPercent = fullWindowPercent
        self.remainingWeeklyPercent = remaining
        self.remainingFullWindows = remainingWindows
        self.roundedRemainingFullWindows = Int(ceil(remainingWindows))
        self.timeUntilWeeklyReset = weeklyReset.timeIntervalSince(now)
        self.targetWeeklyUsedPercent = targetUsed
        self.targetGapPercent = gap
        self.targetGapFullWindows = gapWindows
        self.pace = gap > tolerance ? .behind : gap < -tolerance ? .ahead : .onTrack
        self.suggestedAdditionalWindowsToday = gap > tolerance
            ? Int(ceil(gap / fullWindowPercent))
            : 0
        self.requiredWindowsPerDayUntilTarget = deadline > now
            ? remainingWindows / (deadline.timeIntervalSince(now) / 86_400)
            : nil
    }
}

struct ClaudeWeeklyPaceDay: Identifiable, Equatable, Sendable {
    let index: Int
    let date: Date
    let actualWindows: Double?
    let suggestedWindows: Int
    let isToday: Bool
    let isResetDay: Bool

    var id: Int { index }
    var fullWindowDots: Int { actualWindows.map { max(0, Int(floor($0 + 0.000_001))) } ?? 0 }
    var hasPartialWindowDot: Bool { actualWindows.map { $0 - floor($0 + 0.000_001) >= 0.05 } ?? false }

    /// Keep today visible in seven calendar columns. A rolling quota can
    /// touch eight dates; the first partial date leaves after that date ends.
    static func build(
        plan: ClaudeWeeklyPacePlan,
        history: ClientQuotaHistory?,
        now: Date,
        calendar: Calendar = .current
    ) -> [Self] {
        let cycleStart = plan.weeklyResetsAt.addingTimeInterval(-ClaudeWeeklyPacePlan.weeklyCycleDuration)
        let lastDay = calendar.startOfDay(for: plan.weeklyResetsAt.addingTimeInterval(-0.001))
        let firstDay = min(calendar.startOfDay(for: now), calendar.date(byAdding: .day, value: -6, to: lastDay)!)
        let deadline = plan.weeklyResetsAt.addingTimeInterval(-ClaudeWeeklyPacePlan.earlyFinishLeadTime)
        let observations = (history?.samples ?? []).filter { sample in
            sample.windowID == "7d" && sample.observedAt >= cycleStart && sample.observedAt <= now
                && sample.usedPercent.isFinite && (0...100).contains(sample.usedPercent)
                && (sample.resetsAt.map { abs($0.timeIntervalSince(plan.weeklyResetsAt)) <= 300 } ?? true)
        }.sorted { $0.observedAt < $1.observedAt }

        var scheduledEquivalent = 0.0
        var scheduledWhole = 0
        return (0..<7).map { index in
            let date = calendar.date(byAdding: .day, value: index, to: firstDay)!
            let start = max(date, cycleStart)
            let end = min(calendar.date(byAdding: .day, value: 1, to: date)!, plan.weeklyResetsAt)
            let isToday = calendar.isDate(date, inSameDayAs: now)
            let samples = observations.filter { $0.observedAt >= start && $0.observedAt < end }
            // Never carry a stale value across unobserved days and call the gap zero.
            // With sparse history, show only the increase actually observed that day.
            let previous = observations.last { $0.observedAt < start && start.timeIntervalSince($0.observedAt) <= 1200 }
            let baseline = previous?.usedPercent ?? (start == cycleStart ? 0 : samples.first?.usedPercent)
            let actual: Double?
            if let last = samples.last, let baseline,
               samples.count >= 2 || previous != nil || start == cycleStart {
                actual = max(0, last.usedPercent - baseline) / plan.fullWindowPercent
            } else {
                actual = nil
            }
            let available = max(0, min(end, deadline).timeIntervalSince(max(start, now)))
            let suggestion: Int
            if let perDay = plan.requiredWindowsPerDayUntilTarget {
                scheduledEquivalent += perDay * available / 86400
                let total = Int(ceil(min(plan.remainingFullWindows, scheduledEquivalent) - 0.000_001))
                suggestion = max(0, total - scheduledWhole)
                scheduledWhole = total
            } else {
                suggestion = isToday ? plan.roundedRemainingFullWindows : 0
            }
            return Self(index: index, date: date, actualWindows: actual,
                suggestedWindows: suggestion, isToday: isToday, isResetDay: calendar.isDate(date, inSameDayAs: lastDay))
        }
    }

}

enum ClaudeWeeklyPaceText {
    static func countdown(_ interval: TimeInterval) -> String {
        guard interval > 0 else { return "已重置" }
        let totalHours = Int(interval / 3_600)
        let days = totalHours / 24
        let hours = totalHours % 24
        return days > 0 ? "\(days)天\(hours)小时" : "\(hours)小时"
    }

    static func reset(_ date: Date, now: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = timeZone
        formatter.dateFormat = "EEE HH:mm"
        return "\(formatter.string(from: date)) 重置（还剩 \(countdown(date.timeIntervalSince(now)))）"
    }

    static func percent(_ value: Double) -> String {
        "\(Int(value.rounded()))%"
    }

    static func paceLabel(_ pace: ClaudeWeeklyPacePlan.Pace) -> String {
        switch pace {
        case .ahead: "超前"
        case .onTrack: "正好"
        case .behind: "落后"
        }
    }
}
