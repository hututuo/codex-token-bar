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
