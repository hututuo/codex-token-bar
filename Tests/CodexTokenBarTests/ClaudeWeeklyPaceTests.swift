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

    private func localCalendar(_ zone: String = "Asia/Shanghai") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }

    func testLocalDaysAndResetDayTruncation() throws {
        let reset = date("2026-12-09T19:00:00+08:00")
        let now = date("2026-12-05T08:00:00+08:00")
        let quota = ClaudeLocalQuota(state: "available", capturedAt: now, fiveHour: nil, sevenDay: .init(usedPercent: 23, resetsAt: reset))
        let plan = try XCTUnwrap(ClaudeWeeklyPacePlan(snapshot: quota, now: now))
        let calendar = localCalendar()
        let samples: [ClientQuotaHistorySample] = [
            .init(windowID: "7d", observedAt: date("2026-12-03T23:55:00+08:00"), usedPercent: 10, resetsAt: reset),
            .init(windowID: "7d", observedAt: date("2026-12-04T00:05:00+08:00"), usedPercent: 22, resetsAt: reset),
            .init(windowID: "7d", observedAt: date("2026-12-05T07:00:00+08:00"), usedPercent: 23, resetsAt: reset)
        ]
        let history = ClientQuotaHistory(client: "claudeDesktop", source: "desktop", pool: "", samples: samples)
        let days = ClaudeWeeklyPaceDay.build(plan: plan, history: history, now: now, calendar: calendar)
        XCTAssertEqual(days.count, 7)
        XCTAssertTrue(days.allSatisfy { calendar.component(.hour, from: $0.date) == 0 })
        XCTAssertEqual(days.first?.date, date("2026-12-03T00:00:00+08:00"))
        XCTAssertEqual(try XCTUnwrap(days[1].actualWindows), 1, accuracy: 0.001)
        XCTAssertNil(days[0].actualWindows) // One isolated observation is not zero usage.
        XCTAssertNil(days[2].actualWindows)
        XCTAssertTrue(days[2].isToday)
        XCTAssertTrue(days[6].isResetDay)
        XCTAssertEqual(days[6].suggestedWindows, 0) // Early-finish deadline already passed.
        XCTAssertEqual(days.map(\.suggestedWindows).reduce(0, +), plan.roundedRemainingFullWindows)
        XCTAssertEqual(try XCTUnwrap(plan.requiredWindowsPerDayUntilTarget), 77 / 12 / (83.0 / 24), accuracy: 0.001)
        XCTAssertTrue(ClaudeWeeklyPaceText.reset(reset, now: now, timeZone: calendar.timeZone).contains("周三 19:00"))
    }

    func testMidnightResetAndDSTUseCalendarDates() throws {
        let calendar = localCalendar("America/Los_Angeles")
        let reset = date("2026-11-04T00:00:00-08:00")
        let now = date("2026-11-01T12:00:00-08:00")
        let quota = ClaudeLocalQuota(state: "available", capturedAt: now, fiveHour: nil, sevenDay: .init(usedPercent: 40, resetsAt: reset))
        let plan = try XCTUnwrap(ClaudeWeeklyPacePlan(snapshot: quota, now: now))
        let days = ClaudeWeeklyPaceDay.build(plan: plan, history: nil, now: now, calendar: calendar)
        XCTAssertEqual(days.last?.date, date("2026-11-03T00:00:00-08:00"))
        XCTAssertTrue(days.allSatisfy { calendar.component(.hour, from: $0.date) == 0 })
        XCTAssertEqual(days[5].date.timeIntervalSince(days[4].date), 25 * 3600)
    }

    func testFirstPartialCycleDateStillHighlightsToday() throws {
        let reset = date("2026-12-09T19:00:00+08:00")
        let now = date("2026-12-02T20:00:00+08:00")
        let quota = ClaudeLocalQuota(state: "available", capturedAt: now, fiveHour: nil,
            sevenDay: .init(usedPercent: 0, resetsAt: reset))
        let plan = try XCTUnwrap(ClaudeWeeklyPacePlan(snapshot: quota, now: now))
        let days = ClaudeWeeklyPaceDay.build(plan: plan, history: nil, now: now, calendar: localCalendar())
        XCTAssertEqual(days.count, 7)
        XCTAssertTrue(days[0].isToday)
        XCTAssertEqual(days[0].date, date("2026-12-02T00:00:00+08:00"))
    }

    func testResetDayDoesNotIncludeNextCycleSamples() throws {
        let reset = date("2026-12-09T19:00:00+08:00")
        let now = reset.addingTimeInterval(-60)
        let quota = ClaudeLocalQuota(state: "available", capturedAt: now, fiveHour: nil, sevenDay: .init(usedPercent: 90, resetsAt: reset))
        let plan = try XCTUnwrap(ClaudeWeeklyPacePlan(snapshot: quota, now: now))
        let history = ClientQuotaHistory(client: "claudeDesktop", source: "desktop", pool: "", samples: [
            .init(windowID: "7d", observedAt: reset.addingTimeInterval(-3600), usedPercent: 78, resetsAt: reset),
            .init(windowID: "7d", observedAt: now, usedPercent: 90, resetsAt: reset),
            .init(windowID: "7d", observedAt: reset, usedPercent: 0, resetsAt: reset.addingTimeInterval(604800))
        ])
        let days = ClaudeWeeklyPaceDay.build(plan: plan, history: history, now: now, calendar: localCalendar())
        XCTAssertEqual(try XCTUnwrap(days.last?.actualWindows), 1, accuracy: 0.001)
        XCTAssertNil(plan.requiredWindowsPerDayUntilTarget)
    }

    func testDailyProjectionDoesNotInventMissingHistoricalConsumption() throws {
        let plan = try XCTUnwrap(ClaudeWeeklyPacePlan(snapshot: snapshot(), now: now))
        let days = ClaudeWeeklyPaceDay.build(plan: plan, history: nil, now: now)
        XCTAssertTrue(days.allSatisfy { $0.actualWindows == nil })
    }
}
