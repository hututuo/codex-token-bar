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

    func testPlanRequiresFreshWeeklyDataAndValidConfiguration() {
        XCTAssertNil(ClaudeWeeklyPacePlan(snapshot: .missing, now: now))
        XCTAssertNil(ClaudeWeeklyPacePlan(snapshot: snapshot(weeklyReset: 0), now: now))
        XCTAssertNil(ClaudeWeeklyPacePlan(snapshot: snapshot(), now: now, fullWindowPercent: .infinity))
        XCTAssertNil(ClaudeWeeklyPacePlan(snapshot: snapshot(), now: now, fullWindowPercent: 0))
    }

    func testActiveShortWindowIsPreserved() throws {
        let input = snapshot()
        let plan = try XCTUnwrap(ClaudeWeeklyPacePlan(snapshot: input, now: now))
        XCTAssertEqual(plan.activeFiveHourWindow, input.fiveHour)
    }

    func testExpiredShortWindowKeepsWeeklyPlanAndSevenDays() throws {
        for reset in [0.0, -3_600.0] {
            let plan = try XCTUnwrap(ClaudeWeeklyPacePlan(snapshot: snapshot(fiveReset: reset), now: now))
            XCTAssertNil(plan.activeFiveHourWindow)
            XCTAssertEqual(plan.weeklyUsedPercent, 50)
            XCTAssertEqual(ClaudeWeeklyPaceDay.build(plan: plan, history: nil, now: now).count, 7)
            XCTAssertEqual(plan.remainingFullWindows, 50.0 / 12, accuracy: 0.001)
        }
    }

    func testMissingOrIncompleteShortWindowKeepsIdenticalWeeklyPlan() throws {
        let input = snapshot()
        let expected = try XCTUnwrap(ClaudeWeeklyPacePlan(snapshot: snapshot(fiveReset: 0), now: now))
        let windows: [ClaudeLocalQuota.Window?] = [nil,
            .init(usedPercent: 0, resetsAt: nil),
            .init(usedPercent: .nan, resetsAt: now.addingTimeInterval(60))]
        for window in windows {
            let quota = ClaudeLocalQuota(state: "available", capturedAt: now,
                fiveHour: window, sevenDay: input.sevenDay)
            XCTAssertEqual(try XCTUnwrap(ClaudeWeeklyPacePlan(snapshot: quota, now: now)), expected)
        }
    }

    func testMissingIncompleteOrExpiredWeeklyDataCannotBuildPlan() {
        let input = snapshot()
        let windows: [ClaudeLocalQuota.Window?] = [nil,
            .init(usedPercent: 23, resetsAt: nil),
            .init(usedPercent: 23, resetsAt: now),
            .init(usedPercent: 23, resetsAt: now.addingTimeInterval(-60)),
            .init(usedPercent: .nan, resetsAt: now.addingTimeInterval(60))]
        for window in windows {
            let quota = ClaudeLocalQuota(state: "available", capturedAt: now,
                fiveHour: input.fiveHour, sevenDay: window)
            XCTAssertNil(ClaudeWeeklyPacePlan(snapshot: quota, now: now))
        }
    }

    func testCountdownUsesDaysAndHours() {
        XCTAssertEqual(ClaudeWeeklyPaceText.countdown(8 * 86_400 + 4 * 3_600 + 59), "8天4小时")
        XCTAssertEqual(ClaudeWeeklyPaceText.countdown(23 * 3_600), "23小时")
        XCTAssertEqual(ClaudeWeeklyPaceText.countdown(0), "已重置")
    }

    func testDailyProjectionSeparatesActualWindowDotsAndFutureSuggestions() throws {
        let cycleStart = now.addingTimeInterval(-4 * 86_400)
        let weekReset = now.addingTimeInterval(3 * 86_400)
        let plan = try XCTUnwrap(ClaudeWeeklyPacePlan(snapshot: snapshot(weeklyUsed: 50, weeklyReset: 3 * 86_400), now: now))
        let history = ClientQuotaHistory(client: "claudeDesktop", source: "desktop", pool: "", samples: [
            .init(windowID: "7d", observedAt: cycleStart.addingTimeInterval(12 * 3_600), usedPercent: 18, resetsAt: weekReset),
            .init(windowID: "7d", observedAt: cycleStart.addingTimeInterval(36 * 3_600), usedPercent: 30, resetsAt: weekReset),
            .init(windowID: "7d", observedAt: cycleStart.addingTimeInterval(60 * 3_600), usedPercent: 42, resetsAt: weekReset),
            .init(windowID: "7d", observedAt: now, usedPercent: 50, resetsAt: weekReset)
        ])

        let days = ClaudeWeeklyPaceDay.build(plan: plan, history: history, now: now)
        XCTAssertEqual(days.count, 7)
        XCTAssertEqual(try XCTUnwrap(days[0].actualWindows), 1.5, accuracy: 0.001)
        XCTAssertEqual(days[0].fullWindowDots, 1)
        XCTAssertTrue(days[0].hasPartialWindowDot)
        XCTAssertEqual(try XCTUnwrap(days[1].actualWindows), 1, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(days[2].actualWindows), 1, accuracy: 0.001)
        XCTAssertTrue(days[4].isToday)
        XCTAssertEqual(days[4].suggestedWindows, 2)
        XCTAssertTrue(days[6].isResetDay)
        XCTAssertEqual(days[4...6].map(\.suggestedWindows), [2, 3, 0])
    }

    func testDailyProjectionDoesNotInventMissingHistoricalConsumption() throws {
        let plan = try XCTUnwrap(ClaudeWeeklyPacePlan(snapshot: snapshot(), now: now))
        let days = ClaudeWeeklyPaceDay.build(plan: plan, history: nil, now: now)
        XCTAssertTrue(days.allSatisfy { $0.actualWindows == nil })
    }
}
