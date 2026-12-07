import AppKit
import XCTest
@testable import CodexTokenBar

final class HistoryMemoryRetentionTests: XCTestCase {
    /// Subtract the slice offset to identify the shared allocation without
    /// retaining any unsafe pointer beyond its withUnsafeBufferPointer closure.
    static func backingBuffers(_ slices: [ArraySlice<QuotaHistoryObservation>]) -> Set<UInt> {
        Set(slices.filter { !$0.isEmpty }.map { slice in
            slice.withUnsafeBufferPointer {
                UInt(bitPattern: $0.baseAddress!) - UInt(slice.startIndex * MemoryLayout<QuotaHistoryObservation>.stride)
            }
        })
    }

    func testManyObservedBucketsUseOneBufferPerWindowWithoutLosingSamples() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let samples = (0..<1000).flatMap { index in
            ["5h", "7d"].map { window in
                ClientQuotaHistorySample(windowID: window, observedAt: now.addingTimeInterval(Double(index - 1000) * 300),
                    usedPercent: Double(index % 100), resetsAt: nil)
            }
        }
        let history = ClientQuotaHistory(client: "claudeCode", source: "fixture", pool: "", samples: samples)
        let bins = history.buckets(interval: 300, now: now, includeEmptyBuckets: false)
        XCTAssertEqual(bins.flatMap(\.fiveHourObservations).count, 1000)
        XCTAssertEqual(bins.flatMap(\.sevenDayObservations).count, 1000)
        XCTAssertEqual(Self.backingBuffers(bins.map(\.fiveHourObservations)).count, 1)
        XCTAssertEqual(Self.backingBuffers(bins.map(\.sevenDayObservations)).count, 1)
        XCTAssertEqual(bins.flatMap(\.fiveHourObservations).map(\.observedAt),
            samples.filter { $0.windowID == "5h" }.map(\.observedAt))
        XCTAssertTrue(history.buckets(interval: 300, now: now.addingTimeInterval(40 * 86400),
            includeEmptyBuckets: false).isEmpty)
    }

    @MainActor
    func testReleasedCodexProjectionKeepsSummaryAndSafetyButDropsHistory() {
        let full = DashboardSnapshot.sample
        let released = CodexUsageStore.releasingChartHistory(from: full)
        XCTAssertEqual(released.stats.totalTokens, full.stats.totalTokens)
        XCTAssertEqual(released.dailyUsage, full.dailyUsage)
        XCTAssertEqual(released.cacheUsage.total, full.cacheUsage.total)
        XCTAssertEqual(released.cacheUsage.modelBreakdowns, full.cacheUsage.modelBreakdowns)
        XCTAssertTrue(released.recentBins.isEmpty && released.hourlyUsage.isEmpty)
        XCTAssertTrue(released.cacheUsage.daily.isEmpty && released.cacheUsage.hourly.isEmpty
            && released.cacheUsage.recentBins.isEmpty && released.cacheUsage.attributionEvents.isEmpty)
        XCTAssertTrue(released.cacheUsage.sessions.isEmpty && released.cacheUsage.turns.isEmpty)
        XCTAssertFalse(released.cacheUsage.attributionEventsComplete)
        XCTAssertFalse(released.cacheUsage.attributionModelBucketsComplete)
        XCTAssertNil(released.preciseTimeSeriesGeneratedAt)
        XCTAssertEqual(released.coverageKind, .summary)
        XCTAssertEqual(released.exactGeneration, full.exactGeneration)
        XCTAssertEqual(released.cacheUsage.attributionUnsafeSinceGeneration, full.cacheUsage.attributionUnsafeSinceGeneration)
        let restored = CodexUsageStore.mergeSnapshots(full, into: released)
        XCTAssertEqual(restored.recentBins, full.recentBins)
        XCTAssertEqual(restored.cacheUsage.attributionEvents, full.cacheUsage.attributionEvents)
    }

    @MainActor
    func testSnapshotCacheCannotRefillAfterConsumerClosesAndCanResume() {
        let cache = CodexUsageAnalyzer.SessionEventCache()
        let root = "/tmp/tokenbar-history-memory-\(UUID().uuidString)"
        let signature = CodexUsageAnalyzer.SessionTreeSignature(localDate: "2026-12-07", utcOffsetSeconds: 0,
            files: [], stateDatabase: nil, attributionProvenanceEpoch: "fixture", attributionGeneration: 1,
            aggregateBoundary: nil)
        let full = DashboardSnapshot.sample
        cache.storeHydratedSnapshot(full, for: root, signature: signature)
        XCTAssertEqual(cache.retainedSnapshotCount, 1)
        cache.setSnapshotRetention(false, for: root)
        XCTAssertEqual(cache.retainedSnapshotCount, 0)
        cache.storeHydratedSnapshot(full, for: root, signature: signature)
        XCTAssertNil(cache.snapshot(for: root, signature: signature))
        XCTAssertEqual(cache.retainedSnapshotCount, 0)
        cache.setSnapshotRetention(true, for: root)
        cache.storeHydratedSnapshot(full, for: root, signature: signature)
        XCTAssertEqual(cache.snapshot(for: root, signature: signature)?.stats.totalTokens, full.stats.totalTokens)
    }
    @MainActor
    func testWeeklyPaceHistoryIsReleasedAfterLastPopoverConsumerCloses() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "HistoryMemoryRetention.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        let quota = ClaudeLocalQuota(state: "available", capturedAt: now,
            fiveHour: .init(usedPercent: 10, resetsAt: now.addingTimeInterval(3600)),
            sevenDay: .init(usedPercent: 40, resetsAt: now.addingTimeInterval(3 * 86400)))
        let store = MultiClientUsageStore(defaults: defaults, databaseURL: directory.appendingPathComponent("history.sqlite"),
            quotaReader: { quota }, desktopQuotaReader: { .missing },
            antigravityQuotaReader: { .init(client: "antigravity", state: "missing", source: "unsupported", windows: [], notice: "") })
        let controller = ClaudeWeeklyPaceMenuBarController(store: store)
        let sidebar = UUID()
        func waitFor(_ ready: () -> Bool) async {
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while !ready(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(ready())
        }
        store.refreshLocalQuotaCaches(force: true)
        await waitFor { store.claudeQuota == quota }
        XCTAssertTrue(store.quotaHistories.isEmpty)
        controller.setHistoryPresented(true)
        await waitFor { !store.quotaHistories.isEmpty }
        XCTAssertNotNil(ClaudeWeeklyPacePlan(snapshot: store.claudeQuota, now: now))
        store.setQuotaHistoryDemand(.sidebar, consumer: sidebar)
        controller.setHistoryPresented(false)
        await waitFor { !store.quotaHistories.isEmpty && store.quotaHistories.allSatisfy { $0.hourlyBins.isEmpty } }
        store.setQuotaHistoryDemand(nil, consumer: sidebar)
        XCTAssertTrue(store.quotaHistories.isEmpty)
        XCTAssertEqual(store.claudeQuota, quota, "the background menu estimate remains available")
        controller.setHistoryPresented(true)
        await waitFor { store.quotaHistories.contains { !$0.hourlyBins.isEmpty } }
        controller.popoverDidClose(Notification(name: NSPopover.didCloseNotification))
        XCTAssertTrue(store.quotaHistories.isEmpty)
    }

}
