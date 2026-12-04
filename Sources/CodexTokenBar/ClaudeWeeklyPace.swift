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

    let fiveHourUsedPercent: Double
    let fiveHourResetsAt: Date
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
              let fiveHour = snapshot.fiveHour, let fiveHourReset = fiveHour.resetsAt,
              let weekly = snapshot.sevenDay, let weeklyReset = weekly.resetsAt,
              (0...100).contains(fiveHour.usedPercent), (0...100).contains(weekly.usedPercent),
              fullWindowPercent.isFinite, (0.1...100).contains(fullWindowPercent),
              fiveHourReset > now, weeklyReset > now else { return nil }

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

        self.fiveHourUsedPercent = fiveHour.usedPercent
        self.fiveHourResetsAt = fiveHourReset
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

    static func build(
        plan: ClaudeWeeklyPacePlan,
        history: ClientQuotaHistory?,
        now: Date
    ) -> [Self] {
        let cycleStart = plan.weeklyResetsAt.addingTimeInterval(-ClaudeWeeklyPacePlan.weeklyCycleDuration)
        let currentIndex = min(6, max(0, Int(now.timeIntervalSince(cycleStart) / 86_400)))
        let deadline = plan.weeklyResetsAt.addingTimeInterval(-ClaudeWeeklyPacePlan.earlyFinishLeadTime)
        let observations = (history?.samples ?? []).filter { sample in
            sample.windowID == "7d" && sample.observedAt >= cycleStart && sample.observedAt <= now
                && (sample.resetsAt.map { abs($0.timeIntervalSince(plan.weeklyResetsAt)) <= 300 } ?? true)
        }.sorted { $0.observedAt < $1.observedAt }

        func latest(at boundary: Date) -> ClientQuotaHistorySample? {
            observations.last { $0.observedAt <= boundary }
        }

        let naturalDailyTarget = plan.requiredWindowsPerDayUntilTarget.map { Int(ceil(max(0, $0))) } ?? 0
        let todaySuggestion = max(plan.suggestedAdditionalWindowsToday, naturalDailyTarget)
        let futureIndices = (0..<7).filter { $0 > currentIndex
            && cycleStart.addingTimeInterval(Double($0) * 86_400) < deadline }
        var futureWholeWindows = Int(ceil(max(0, plan.remainingFullWindows - Double(todaySuggestion))))

        return (0..<7).map { (index: Int) -> Self in
            let start = cycleStart.addingTimeInterval(Double(index) * 86_400)
            let end = min(start.addingTimeInterval(86_400), plan.weeklyResetsAt)
            let isToday = index == currentIndex
            let baseline = latest(at: start)
            let final = latest(at: min(end, now))
            let baselineUsed: Double? = baseline?.usedPercent ?? (index == 0 ? 0 : nil)
            let actual: Double? = if let final, let baselineUsed {
                max(0, (final.usedPercent - baselineUsed) / plan.fullWindowPercent)
            } else {
                nil
            }
            var suggestion = isToday ? todaySuggestion : 0
            if futureIndices.contains(index), !futureIndices.isEmpty {
                suggestion = Int(ceil(Double(futureWholeWindows) / Double(futureIndices.filter { $0 >= index }.count)))
                futureWholeWindows = max(0, futureWholeWindows - suggestion)
            }
            return Self(index: index, date: start, actualWindows: actual, suggestedWindows: suggestion,
                isToday: isToday, isResetDay: index == 6)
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
