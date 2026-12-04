import XCTest
@testable import CodexTokenBar

final class ClaudeWeeklyPaceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func snapshot(at base: Date? = nil, fiveUsed: Double = 40, weeklyUsed: Double = 50,
                         fiveReset: TimeInterval = 3_600, weeklyReset: TimeInterval = 3 * 86_400) -> ClaudeLocalQuota {
        let base = base ?? now
        return ClaudeLocalQuota(state: "available", capturedAt: base,
            fiveHour: .init(usedPercent: fiveUsed, resetsAt: base.addingTimeInterval(fiveReset)),
            sevenDay: .init(usedPercent: weeklyUsed, resetsAt: base.addingTimeInterval(weeklyReset)))
    }

    func testPlanningUsesConfigurableWindowPercentageAndEarlyFinishTarget() throws {
        // At cycle day 4 of a seven-day week, the six-day early-finish plan
        // targets 66.7% usage. Actual usage is 50%, so the deficit is 16.7%.
        let plan = try XCTUnwrap(ClaudeWeeklyPacePlan(
            snapshot: snapshot(weeklyUsed: 50, weeklyReset: 3 * 86_400),
            now: now))

        XCTAssertEqual(plan.fullWindowPercent, 12)
        XCTAssertEqual(plan.remainingWeeklyPercent, 50, accuracy: 0.001)
        XCTAssertEqual(plan.remainingFullWindows, 50.0 / 12.0, accuracy: 0.001)
        XCTAssertEqual(plan.roundedRemainingFullWindows, 5)
        XCTAssertEqual(plan.targetWeeklyUsedPercent, 100.0 / 6.0 * 4.0, accuracy: 0.001)
        XCTAssertEqual(plan.targetGapPercent, 100.0 / 6.0 * 4.0 - 50, accuracy: 0.001)
        XCTAssertEqual(plan.targetGapFullWindows, plan.targetGapPercent / 12, accuracy: 0.001)
        XCTAssertEqual(plan.suggestedAdditionalWindowsToday, 2)
        XCTAssertEqual(plan.pace, .behind)
        XCTAssertEqual(try XCTUnwrap(plan.requiredWindowsPerDayUntilTarget), 50.0 / 12.0 / 2.0, accuracy: 0.001)

        let custom = try XCTUnwrap(ClaudeWeeklyPacePlan(
            snapshot: snapshot(weeklyUsed: 50, weeklyReset: 3 * 86_400),
            now: now, fullWindowPercent: 10))
        XCTAssertEqual(custom.remainingFullWindows, 5, accuracy: 0.001)
        XCTAssertEqual(custom.suggestedAdditionalWindowsToday, 2)
    }

    func testPaceCanBeAheadOrOnTrackAndFinishedTargetStopsDailyEstimate() throws {
        let aheadSnapshot = snapshot(weeklyUsed: 80, weeklyReset: 3 * 86_400)
        XCTAssertEqual(try XCTUnwrap(ClaudeWeeklyPacePlan(snapshot: aheadSnapshot, now: now)).pace, .ahead)
        XCTAssertEqual(try XCTUnwrap(ClaudeWeeklyPacePlan(snapshot: aheadSnapshot, now: now)).suggestedAdditionalWindowsToday, 0)

        let onTrackSnapshot = snapshot(weeklyUsed: 66.7, weeklyReset: 3 * 86_400)
        XCTAssertEqual(try XCTUnwrap(ClaudeWeeklyPacePlan(snapshot: onTrackSnapshot, now: now)).pace, .onTrack)

        let afterTarget = now.addingTimeInterval(6 * 86_400)
        let lateSnapshot = snapshot(at: afterTarget, weeklyUsed: 75, weeklyReset: 12 * 3_600)
        let late = try XCTUnwrap(ClaudeWeeklyPacePlan(snapshot: lateSnapshot, now: afterTarget))
        XCTAssertNil(late.requiredWindowsPerDayUntilTarget)
        XCTAssertEqual(late.targetWeeklyUsedPercent, 100, accuracy: 0.001)
    }

    func testPlanRequiresFreshUsableWindowsAndValidConfiguration() {
        XCTAssertNil(ClaudeWeeklyPacePlan(snapshot: .missing, now: now))
        XCTAssertNil(ClaudeWeeklyPacePlan(snapshot: snapshot(weeklyReset: 0), now: now))
        XCTAssertNil(ClaudeWeeklyPacePlan(snapshot: snapshot(), now: now, fullWindowPercent: .infinity))
        XCTAssertNil(ClaudeWeeklyPacePlan(snapshot: snapshot(), now: now, fullWindowPercent: 0))
    }

    func testCountdownUsesDaysAndHours() {
        XCTAssertEqual(ClaudeWeeklyPaceText.countdown(8 * 86_400 + 4 * 3_600 + 59), "8天4小时")
        XCTAssertEqual(ClaudeWeeklyPaceText.countdown(23 * 3_600), "23小时")
        XCTAssertEqual(ClaudeWeeklyPaceText.countdown(0), "已重置")
    }
}
