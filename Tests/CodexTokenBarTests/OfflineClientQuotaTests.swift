import XCTest
@testable import CodexTokenBar

final class OfflineClientQuotaTests: XCTestCase {
    func testReaderSourcesForSameOrganizationCanJoinWithoutMixingOrganizations() {
        let org = "4A6F50D8-2C34-45EC-8B45-54CF57F6A901"
        let desktopHistory = ClientQuotaSourceIdentity.scoped("local-desktop-history", organization: org)
        let httpCache = ClientQuotaSourceIdentity.scoped("local-desktop-http-cache", organization: org)
        let anotherOrg = ClientQuotaSourceIdentity.scoped("local-desktop-http-cache", organization: "another-org")
        XCTAssertTrue(ClientQuotaSourceIdentity.sameScope(desktopHistory, httpCache))
        XCTAssertFalse(ClientQuotaSourceIdentity.sameScope(desktopHistory, anotherOrg))
        XCTAssertTrue(ClientQuotaSourceIdentity.sameScope("local-statusline", "local-statusline"))
        XCTAssertFalse(ClientQuotaSourceIdentity.sameScope("local-statusline", httpCache))
    }

    func testDesktopCacheRetainsOvernightAndResetBoundaryReadingsWithoutInferringUsage() throws {
        let rows = try XCTUnwrap(try fixture()["claude"] as? [[String: Any]])
        let row = try XCTUnwrap(rows.first { $0["name"] as? String == "zstd" })
        let bytes = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(row["entryBase64"] as? String)))
        let sampled = Date(timeIntervalSince1970: try XCTUnwrap(row["now"] as? Double))
        let now = sampled.addingTimeInterval(13 * 3600)
        let decoded = try XCTUnwrap(ClaudeDesktopHTTPCache.decode(bytes, now: now))
        XCTAssertEqual(decoded.state, "available")
        XCTAssertEqual(decoded.fiveHour?.usedPercent, 30)
        XCTAssertEqual(decoded.sevenDay?.usedPercent, 90)
        XCTAssertLessThan(try XCTUnwrap(decoded.capturedAt), sampled)
        let reading = ClaudeCapturedQuotaProvider(snapshot: decoded, client: .claudeDesktop).reading()
        let items = ClientQuotaProjection.items(codex: .empty, localReadings: [reading], now: now).filter { $0.client == "claudeDesktop" }
        XCTAssertEqual(items.map(\.remaining), [70, 10])
        XCTAssertEqual(items.map(\.status), ["重置待更新", "缓存"])
        XCTAssertTrue(items[0].accessibleValue.contains("重置待更新"))
        XCTAssertTrue(items.allSatisfy { ClientQuotaSelection().includes($0) && $0.source.contains("采样于") })
        XCTAssertFalse(ClientQuotaPresentation.shouldAutomaticallyShow(reading, now: sampled.addingTimeInterval(4 * 86400)))
    }
    private func fixture() throws -> [String: Any] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("fixtures/local-quota-caches.json"))) as? [String: Any])
    }

    func testSharedHTTPFixturesValidateIntegrityAgeEncodingAndRealZero() throws {
        let cases = try XCTUnwrap(try fixture()["claude"] as? [[String: Any]])
        for row in cases {
            let name = try XCTUnwrap(row["name"] as? String)
            let bytes = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(row["entryBase64"] as? String)))
            let now = Date(timeIntervalSince1970: try XCTUnwrap(row["now"] as? Double))
            let reading = ClaudeDesktopHTTPCache.decode(bytes, now: now)
            XCTAssertEqual(reading?.state, row["expectedState"] as? String, name)
            XCTAssertEqual(reading?.fiveHour?.usedPercent, row["five"] as? Double, name)
            XCTAssertEqual(reading?.sevenDay?.usedPercent, row["seven"] as? Double, name)
            if reading?.state == "available" {
                XCTAssertEqual(reading?.source.map(ClientQuotaSourceIdentity.base), "local-desktop-http-cache")
                XCTAssertTrue(reading?.source?.contains("@scope:") == true)
                XCTAssertNotNil((reading?.fiveHour ?? reading?.sevenDay)?.resetsAt, name)
            }
            var corrupt = bytes; corrupt.removeLast()
            XCTAssertNil(ClaudeDesktopHTTPCache.decode(corrupt, now: now), name)
        }
    }

    func testReaderSelectsNewestStreamingQueryAsOneObservationAndLeavesCacheUntouched() throws {
        let rows = try XCTUnwrap(try fixture()["claude"] as? [[String: Any]])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var originals: [URL: Data] = [:]
        for (index, name) in ["expired", "zstd", "query-parameters"].enumerated() {
            let row = try XCTUnwrap(rows.first { $0["name"] as? String == name })
            let bytes = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(row["entryBase64"] as? String)))
            let file = directory.appendingPathComponent(String(format: "%016x_0", index))
            try bytes.write(to: file)
            originals[file] = bytes
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let reading = try XCTUnwrap(ClaudeDesktopHTTPCache.read(directory: directory, now: now))
        XCTAssertEqual(reading.state, "available")
        XCTAssertEqual(reading.capturedAt, now.addingTimeInterval(-10))
        XCTAssertNil(reading.fiveHour, "Do not borrow the older bare response's window")
        XCTAssertEqual(reading.sevenDay?.usedPercent, 20)
        XCTAssertEqual(ClaudeCapturedQuotaProvider(snapshot: reading, client: .claudeDesktop).reading().windows.count, 1)
        for (file, bytes) in originals { XCTAssertEqual(try Data(contentsOf: file), bytes) }
    }

    func testDesktopCacheSweepSkipsSymlinksSubdirectoriesAndNonCacheNames() throws {
        let rows = try XCTUnwrap(try fixture()["claude"] as? [[String: Any]])
        func bytes(named name: String) throws -> Data {
            let row = try XCTUnwrap(rows.first { $0["name"] as? String == name })
            return try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(row["entryBase64"] as? String)))
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let nested = directory.appendingPathComponent("subdir", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let valid = try bytes(named: "zstd")
        let newest = try bytes(named: "query-parameters")
        try valid.write(to: directory.appendingPathComponent("0000000000000000_0"))
        let nestedEntry = nested.appendingPathComponent("0000000000000002_0")
        try newest.write(to: nestedEntry)
        try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent("0000000000000001_0"),
                                                  withDestinationURL: nestedEntry)
        try newest.write(to: directory.appendingPathComponent("000000000000000A_0"))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(try XCTUnwrap(ClaudeDesktopHTTPCache.read(directory: directory, now: now)),
                       try XCTUnwrap(ClaudeDesktopHTTPCache.decode(valid, now: now)))
    }

    func testSharedAntigravityFixturesKeepModelPoolsAndAccountBoundary() throws {
        for row in try XCTUnwrap(try fixture()["antigravityTools"] as? [[String: Any]]) {
            let reading = AntigravityLocalQuota.decodeTools(try JSONSerialization.data(withJSONObject: row["data"]!),
                selectedID: try XCTUnwrap(row["selectedID"] as? String), now: Date(timeIntervalSince1970: try XCTUnwrap(row["now"] as? Double)))
            XCTAssertEqual(reading.state, row["expectedState"] as? String, row["name"] as? String ?? "")
            XCTAssertEqual(reading.windows.map(\.usedPercent), row["used"] as? [Double])
            XCTAssertFalse(String(describing: reading).contains("DO-NOT-PROJECT"))
        }
        for row in try XCTUnwrap(try fixture()["antigravityState"] as? [[String: Any]]) {
            let reading = AntigravityLocalQuota.decodeState(Data(try XCTUnwrap(row["data"] as? String).utf8),
                now: Date(timeIntervalSince1970: try XCTUnwrap(row["now"] as? Double)))
            XCTAssertEqual(reading.state, row["expectedState"] as? String)
            XCTAssertEqual(reading.windows.map(\.usedPercent), row["used"] as? [Double])
            XCTAssertNil(reading.capturedAt, "DB mtime is not a quota sample timestamp")
            XCTAssertTrue(ClientQuotaProjection.items(codex: .empty, localReadings: [reading])
                .filter { $0.client == "antigravity" }.allSatisfy { $0.remaining == nil })
        }
    }

    func testNewerObservationNeverBorrowsAnotherAccountsMissingWindow() {
        let old = ClaudeLocalQuota(state: "available", capturedAt: Date(timeIntervalSince1970: 100),
            fiveHour: .init(usedPercent: 70, resetsAt: nil), sevenDay: nil)
        let new = ClaudeLocalQuota(state: "available", capturedAt: Date(timeIntervalSince1970: 200),
            fiveHour: nil, sevenDay: .init(usedPercent: 30, resetsAt: Date(timeIntervalSince1970: 500)), source: "local-desktop-http-cache")
        let selected = ClaudeLocalQuota.desktopObservation(history: old, cache: new)
        XCTAssertNil(selected.fiveHour); XCTAssertEqual(selected.sevenDay?.usedPercent, 30)
        let reading = ClaudeCapturedQuotaProvider(snapshot: selected, client: .claudeDesktop).reading()
        XCTAssertEqual(reading.windows.first?.resetsAt, Date(timeIntervalSince1970: 500))
        XCTAssertFalse(reading.notice.contains("重置时间未知"))
        let invalid = ClaudeLocalQuota(state: "invalid", capturedAt: Date(timeIntervalSince1970: 300), fiveHour: nil, sevenDay: nil, source: new.source)
        XCTAssertEqual(ClaudeLocalQuota.desktopObservation(history: old, cache: invalid).state, "invalid")
    }

    func testReaderUsesOnlySelectedToolsAccountWithoutWritingOrFollowingSymlinks() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("accounts"), withIntermediateDirectories: true)
        let row = try XCTUnwrap(try fixture()["antigravityTools"] as? [[String: Any]]).first!
        let bytes = try JSONSerialization.data(withJSONObject: row["data"]!)
        let file = directory.appendingPathComponent("accounts/selected-fixture.json")
        try bytes.write(to: file)
        let index = directory.appendingPathComponent("accounts.json")
        try Data("{\"current_account_id\":\"selected-fixture\",\"accounts\":[{\"id\":\"selected-fixture\"}]}".utf8).write(to: index)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(AntigravityLocalQuota.readTools(directory: directory, now: now).state, "available")
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        let target = directory.appendingPathComponent("unselected.json")
        try FileManager.default.moveItem(at: file, to: target)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        XCTAssertEqual(AntigravityLocalQuota.readTools(directory: directory, now: now).state, "unavailable")
        try Data("{\"current_account_id\":\"../unselected\",\"accounts\":[{\"id\":\"../unselected\"}]}".utf8).write(to: index)
        XCTAssertEqual(AntigravityLocalQuota.readTools(directory: directory, now: now).state, "unavailable")
    }

    func testAntigravityProjectionReachesAllSurfacesAndStaleCacheIsNotCurrent() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let reading = ClientQuotaReading(client: "antigravity", state: "available", source: "local-antigravity-tools",
            windows: [.init(label: "Argon 4", usedPercent: 30, resetsAt: nil, id: "gemini-4-argon"),
                      .init(label: "Opus 5.5", usedPercent: 100, resetsAt: nil, id: "claude-opus-5-5")], notice: "离线缓存", capturedAt: now)
        let items = ClientQuotaProjection.items(codex: .empty, localReadings: [reading], now: now).filter { $0.client == "antigravity" }
        XCTAssertEqual(items.map(\.remaining), [70, 0]); XCTAssertEqual(items.map(\.id), ["antigravity:gemini-4-argon", "antigravity:claude-opus-5-5"])
        XCTAssertTrue(items.allSatisfy(ClientQuotaSelection().includes))
        let stale = ClientQuotaReading(client: reading.client, state: "stale", source: reading.source, windows: reading.windows, notice: "历史缓存", capturedAt: now)
        let old = ClientQuotaProjection.items(codex: .empty, localReadings: [stale], now: now).filter { $0.client == "antigravity" }
        XCTAssertEqual(old.count, 1); XCTAssertNil(old.first?.remaining); XCTAssertEqual(old.first?.status, "额度采样已过期")
    }

    func testDesktopCLIAndInstalledAntigravityKeepIndependentVisibleQuotaStates() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let desktop = ClaudeCapturedQuotaProvider(snapshot: .init(state: "available", capturedAt: now,
            fiveHour: .init(usedPercent: 13, resetsAt: nil), sevenDay: nil), client: .claudeDesktop).reading()
        let cli = ClaudeCapturedQuotaProvider(snapshot: .init(state: "api", capturedAt: nil, fiveHour: nil, sevenDay: nil)).reading()
        let ag = AntigravityLocalQuota.empty()
        let items = ClientQuotaProjection.items(codex: .empty, localReadings: [desktop, cli, ag], now: now).filter { $0.client != "codex" }
        XCTAssertEqual(items.map(\.id), ["claudeDesktop:5h", "claudeCode:api", "antigravity:status"])
        XCTAssertEqual(items.map(\.remaining), [87, nil, nil])
        XCTAssertEqual(items.map(\.compactValue), ["87", "API", "待"])
        XCTAssertEqual(items.last?.accessibleValue, "额度未接入")
        let defaultSelection = ClientQuotaSelection()
        XCTAssertEqual(items.filter(defaultSelection.includes).map(\.id), ["claudeDesktop:5h"])
        let api = try XCTUnwrap(items.first(where: { $0.id == "claudeCode:api" }))
        XCTAssertFalse(defaultSelection.includes(api), "API status remains in the catalog but is not auto-selected")
        var explicitlySelected = defaultSelection
        explicitlySelected.enabled.insert(api.id)
        XCTAssertTrue(explicitlySelected.includes(api), "A user can explicitly enable the API status item")
        XCTAssertTrue(ClientQuotaPresentation.isPresent(cli))
        XCTAssertFalse(ClientQuotaPresentation.isPresent(ag))
        XCTAssertTrue(ClientQuotaPresentation.isPresent(ag, detected: true))
        XCTAssertFalse(ClientQuotaPresentation.isPresent(UnavailableClientQuotaProvider(client: .gemini).reading(), detected: true))
        let stale = ClaudeCapturedQuotaProvider(snapshot: .init(state: "stale", capturedAt: now, fiveHour: nil, sevenDay: nil)).reading()
        let cached = try XCTUnwrap(ClientQuotaProjection.items(codex: .empty, localReadings: [stale], now: now).last)
        XCTAssertEqual(stale.state, "stale")
        XCTAssertEqual(cached.compactValue, "旧")
        XCTAssertNil(cached.remaining)
    }
}
