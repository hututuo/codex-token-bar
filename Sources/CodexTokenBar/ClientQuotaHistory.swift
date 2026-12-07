import Foundation

enum HeatmapQuotaPeriod: String, CaseIterable {
    case fiveHour = "5h", sevenDay = "7d"
    func remaining(_ day: QuotaHistoryDailyBucket) -> Double? {
        self == .fiveHour ? day.fiveHourRemainingPercent : day.sevenDayRemainingPercent
    }
    func count(_ day: QuotaHistoryDailyBucket) -> Int {
        (self == .fiveHour ? day.fiveHourSampleCount : day.sevenDaySampleCount) ?? day.sampleCount
    }
}

struct ClientQuotaHistorySample: Equatable, Sendable {
    let windowID: String
    let observedAt: Date
    let usedPercent: Double
    let resetsAt: Date?
}

/// Adapts a client's independent pool to the existing two-window chart contract.
struct ClientQuotaHistory: Identifiable, Equatable, Sendable {
    let client: String
    let source: String
    let pool: String
    let samples: [ClientQuotaHistorySample]
    var recentBins: [QuotaHistoryRecentBucket] = []
    var hourlyBins: [QuotaHistoryRecentBucket] = []
    var daily: [QuotaHistoryDailyBucket] = []
    var id: String { client + ":" + source + ":" + pool }
    var title: String {
        let name = ClientDisplayScope.title(client)
        return pool.isEmpty ? name : name + " · " + (pool == "gemini" ? "Gemini" : "第三方模型")
    }

    func buckets(interval: TimeInterval, now: Date = Date(), includeEmptyBuckets: Bool = true,
                 days: Int = 30) -> [QuotaHistoryRecentBucket] {
        guard interval.isFinite, interval > 0, days > 0 else { return [] }
        let duration = Double(days) * 86400
        guard let count = Int(exactly: floor(duration / interval)) else { return [] }
        let end = floor(now.timeIntervalSince1970 / interval) * interval
        let start = end - duration + interval
        var index = 0
        var latestFive: ClientQuotaHistorySample?, latestSeven: ClientQuotaHistorySample?
        func value(_ latest: ClientQuotaHistorySample?, at boundary: Date, fallback: Double?) -> Double? {
            guard let latest else { return fallback }
            // Carry a recent observation only within its known reset boundary.
            // Reopening an old disk cache never creates a new observation.
            let fresh = boundary.timeIntervalSince(latest.observedAt) <= 20 * 60
            let beforeReset = latest.resetsAt.map { boundary < $0 } ?? true
            return fresh && beforeReset ? 100 - latest.usedPercent : fallback
        }
        var builder = QuotaHistoryBucketBuilder()
        for offset in 0..<count {
            let date = Date(timeIntervalSince1970: start + Double(offset) * interval)
            let boundary = min(date.addingTimeInterval(interval - 0.000_001), now)
            let fiveStart = builder.five.count, sevenStart = builder.seven.count
            while index < samples.count, samples[index].observedAt <= boundary {
                let sample = samples[index]
                index += 1
                guard let period = Self.period(sample.windowID) else { continue }
                let observation = QuotaHistoryObservation(observedAt: sample.observedAt,
                    remainingPercent: 100 - sample.usedPercent, resetsAt: sample.resetsAt)
                if period == "5h" {
                    latestFive = sample
                    if sample.observedAt >= date { builder.five.append(observation) }
                } else {
                    latestSeven = sample
                    if sample.observedAt >= date { builder.seven.append(observation) }
                }
            }
            let fiveValue = value(latestFive, at: boundary, fallback: builder.five.count > fiveStart ? builder.five.last?.remainingPercent : nil)
            let sevenValue = value(latestSeven, at: boundary, fallback: builder.seven.count > sevenStart ? builder.seven.last?.remainingPercent : nil)
            // Chart axes come from usage bins. A missing quota key is already
            // an explicit gap, so empty accounts need no 30-day placeholder array.
            guard includeEmptyBuckets || fiveValue != nil || sevenValue != nil
                || builder.five.count > fiveStart || builder.seven.count > sevenStart else { continue }
            builder.append(start: date, fiveValue: fiveValue, sevenValue: sevenValue,
                fiveStart: fiveStart, sevenStart: sevenStart)
        }
        return builder.finish()
    }

    static func period(_ windowID: String) -> String? {
        switch windowID {
        case "5h", "gemini-5h", "3p-5h": "5h"
        case "7d", "gemini-weekly", "3p-weekly": "7d"
        default: nil
        }
    }

    static func pool(client: String, windowID: String) -> String? {
        guard period(windowID) != nil else { return nil }
        if client == "antigravity" {
            if windowID.hasPrefix("gemini-") { return "gemini" }
            if windowID.hasPrefix("3p-") { return "3p" }
            return nil
        }
        return ["claudeCode", "claudeDesktop"].contains(client) && ["5h", "7d"].contains(windowID) ? "" : nil
    }
}

struct ClientQuotaChartSource: Identifiable, Equatable {
    let client: String
    var pool = ""
    var historySource: String? = nil
    var historyLabel: String? = nil
    var id: String { (pool.isEmpty ? client : client + ":" + pool) + (historySource.map { "@" + $0 } ?? "") }
    var title: String {
        ClientDisplayScope.title(client) + (pool.isEmpty ? "" : " · " + (pool == "gemini" ? "Gemini" : "第三方模型"))
            + (historySource == nil ? "" : " · " + (historyLabel ?? "历史采样"))
    }
    static func options(clients: Set<String>, histories: [ClientQuotaHistory] = []) -> [Self] {
        let base = [Self(client: "codex"), Self(client: "claudeCode"), Self(client: "claudeDesktop"),
         Self(client: "antigravity", pool: "gemini"), Self(client: "antigravity", pool: "3p")].filter { clients.contains($0.client) }
        let earlier = base.flatMap { source in
            histories.filter { $0.client == source.client && $0.pool == source.pool }.dropFirst().enumerated().map { index, history in
                Self(client: history.client, pool: history.pool, historySource: history.source,
                    historyLabel: ClientQuotaSourceIdentity.historyLabel(history.source, ordinal: index + 1))
            }
        }
        return base + earlier
    }
    static func resolve(_ selection: String, clients: Set<String>, histories: [ClientQuotaHistory] = []) -> Self? {
        let choices = options(clients: clients, histories: histories)
        return choices.first { $0.id == selection } ?? choices.first
    }
    func history(in histories: [ClientQuotaHistory]) -> ClientQuotaHistory? {
        histories.first { $0.client == client && $0.pool == pool && (historySource == nil || $0.source == historySource) }
    }
}

extension MultiClientUsageLedger {
    /// Optional additive table in the existing v2 ledger. Older apps can still open
    /// the file and preserve this table. Codex's account/cycle database is untouched.
    func recordQuotaHistory(_ readings: [ClientQuotaReading], now: Date = Date()) throws {
        try database.transaction { connection in
            try Self.requireSupportedWriteSchema(in: connection)
            try connection.execute("""
                CREATE TABLE IF NOT EXISTS client_quota_observations (
                    client TEXT NOT NULL, source TEXT NOT NULL, window_id TEXT NOT NULL,
                    observed_at REAL NOT NULL, used_percent REAL NOT NULL CHECK(used_percent>=0 AND used_percent<=100),
                    resets_at REAL, PRIMARY KEY(client,source,window_id,observed_at)
                ) WITHOUT ROWID
                """)
            try connection.execute("CREATE INDEX IF NOT EXISTS client_quota_observations_client_time ON client_quota_observations(client,observed_at)")
            try connection.execute("CREATE INDEX IF NOT EXISTS client_quota_observations_source_time ON client_quota_observations(client,source,observed_at)")
            for reading in readings {
                guard ["available", "stale", "cached"].contains(reading.state), reading.source != "unsupported",
                      let captured = reading.capturedAt, captured.timeIntervalSince1970 > 0,
                      captured <= now, captured >= now.addingTimeInterval(-30 * 24 * 60 * 60) else { continue }
                for window in reading.windows {
                    let id = window.id ?? window.label
                    guard ClientQuotaHistory.pool(client: reading.client, windowID: id) != nil,
                          window.usedPercent.isFinite, (0...100).contains(window.usedPercent),
                          window.resetsAt.map({ $0 > captured }) ?? true else { continue }
                    let bindings: [SQLiteBinding] = [.text(reading.client), .text(reading.source), .text(id)]
                    let previous = try connection.readRows("""
                        SELECT observed_at,used_percent,resets_at FROM client_quota_observations
                        WHERE client=? AND source=? AND window_id=? ORDER BY observed_at DESC LIMIT 1
                        """, bindings: bindings) { ($0.date(0)!, $0.double(1)!, $0.date(2)) }.first
                    if let previous, previous.1 == window.usedPercent, previous.2 == window.resetsAt,
                       previous.0 <= captured,
                       floor(previous.0.timeIntervalSince1970 / 300) == floor(captured.timeIntervalSince1970 / 300) { continue }
                    try connection.execute("""
                        INSERT INTO client_quota_observations(client,source,window_id,observed_at,used_percent,resets_at)
                        VALUES(?,?,?,?,?,?) ON CONFLICT(client,source,window_id,observed_at)
                        DO UPDATE SET used_percent=excluded.used_percent,resets_at=excluded.resets_at
                        WHERE used_percent IS NOT excluded.used_percent OR resets_at IS NOT excluded.resets_at
                        """, bindings: bindings + [.date(captured), .double(window.usedPercent), .optionalDate(window.resetsAt)])
                }
            }
        }
    }

    func quotaHistory(readings: [ClientQuotaReading], now: Date = Date(),
                      projection: QuotaHistoryProjection = .dashboard) throws -> [ClientQuotaHistory] {
        let exists = try database.readRows("SELECT 1 FROM sqlite_master WHERE type='table' AND name='client_quota_observations'") { $0.int(0) }.first == 1
        guard exists else { return [] }
        let calendar = Calendar.current
        let firstDay = calendar.date(byAdding: .day, value: -364, to: calendar.startOfDay(for: now)) ?? now
        let recentDays = projection == .dashboard ? 30 : 1
        let carryBeforeSidebar: TimeInterval = projection == .sidebar ? 20 * 60 : 0
        let recentCutoff = now.addingTimeInterval(-Double(recentDays) * 86400 - carryBeforeSidebar)
        var histories: [ClientQuotaHistory] = []
        for reading in readings {
            try Task.checkCancellation()
            let dailyRows = projection == .sidebar ? [] : try database.readRows("""
                SELECT source,window_id,
                CAST(strftime('%s',date(observed_at,'unixepoch','localtime'),'utc') AS INTEGER),
                AVG(100-used_percent),COUNT(*),MIN(observed_at),MAX(observed_at)
                FROM client_quota_observations
                WHERE client=? AND observed_at>=? AND observed_at<=?
                AND used_percent>=0 AND used_percent<=100 AND (resets_at IS NULL OR resets_at>observed_at)
                GROUP BY source,window_id,date(observed_at,'unixepoch','localtime')
                ORDER BY 3,1,2
                """, bindings: [.text(reading.client), .date(firstDay), .date(now)]) {
                    ($0.text(0)!, $0.text(1)!, $0.date(2)!, $0.double(3)!, $0.int(4)!, $0.date(5)!, $0.date(6)!)
                }
            var poolsBySource: [String: Set<String>] = [:]
            if projection == .sidebar {
                // Preserve the same source selector for accounts that only
                // have history outside the sidebar's 24-hour curve.
                try database.forEachRow("""
                    SELECT DISTINCT source,window_id FROM client_quota_observations
                    WHERE client=? AND observed_at>=? AND observed_at<=?
                    AND used_percent>=0 AND used_percent<=100 AND (resets_at IS NULL OR resets_at>observed_at)
                    """, bindings: [.text(reading.client), .date(firstDay), .date(now)]) {
                        if let source = $0.text(0), let window = $0.text(1),
                           let pool = ClientQuotaHistory.pool(client: reading.client, windowID: window) {
                            poolsBySource[source, default: []].insert(pool)
                        }
                    }
            }
            for row in dailyRows {
                if let pool = ClientQuotaHistory.pool(client: reading.client, windowID: row.1) {
                    poolsBySource[row.0, default: []].insert(pool)
                }
            }
            var recentBySource: [String: [String: [ClientQuotaHistorySample]]] = [:]
            var rowCount = 0
            try database.forEachRow("""
                SELECT source,window_id,observed_at,used_percent,resets_at FROM client_quota_observations
                WHERE client=? AND observed_at>=? AND observed_at<=? ORDER BY observed_at DESC LIMIT 500001
                """, bindings: [.text(reading.client), .date(recentCutoff), .date(now)]) {
                    rowCount += 1
                    if rowCount.isMultiple(of: 512) { try Task.checkCancellation() }
                    guard rowCount <= 500_000 else { throw ClientQuotaHistoryError.tooManySamples }
                    let source = $0.text(0)!, window = $0.text(1)!
                    guard let pool = ClientQuotaHistory.pool(client: reading.client, windowID: window) else { return }
                    poolsBySource[source, default: []].insert(pool)
                    recentBySource[source, default: [:]][pool, default: []].append(
                        .init(windowID: window, observedAt: $0.date(2)!, usedPercent: $0.double(3)!, resetsAt: $0.date(4))
                    )
                }
            let sources = [reading.source] + poolsBySource.keys.filter { $0 != reading.source }.sorted()
            for source in sources {
                var poolIDs = poolsBySource[source] ?? []
                // A newly observed account without a valid sample cannot
                // silently fall back to another account's history.
                if source == reading.source, ClientQuotaSourceIdentity.base(source) != source,
                   reading.client == "claudeDesktop" { poolIDs.insert("") }
                var recentByPool = recentBySource.removeValue(forKey: source) ?? [:]
                for pool in poolIDs.sorted() {
                    var samples = recentByPool.removeValue(forKey: pool) ?? []
                    samples.reverse()
                    var history = ClientQuotaHistory(client: reading.client, source: source, pool: pool, samples: samples)
                    history.recentBins = history.buckets(interval: 300, now: now, includeEmptyBuckets: false, days: recentDays)
                    if projection == .dashboard {
                        history.hourlyBins = history.buckets(interval: 3600, now: now, includeEmptyBuckets: false)
                    }
                    let days = Dictionary(grouping: dailyRows.filter {
                        $0.0 == source && ClientQuotaHistory.pool(client: reading.client, windowID: $0.1) == pool
                    }, by: { $0.2 })
                    history.daily = days.keys.sorted().map { date in
                        let values = days[date]!
                        let five = values.first { ClientQuotaHistory.period($0.1) == "5h" }
                        let seven = values.first { ClientQuotaHistory.period($0.1) == "7d" }
                        return QuotaHistoryDailyBucket(date: date, fiveHourRemainingPercent: five?.3,
                            sevenDayRemainingPercent: seven?.3, sampleCount: values.reduce(0) { $0 + $1.4 },
                            fiveHourSampleCount: five?.4 ?? 0, sevenDaySampleCount: seven?.4 ?? 0,
                            firstObservedAt: values.map(\.5).min(), lastObservedAt: values.map(\.6).max())
                    }
                    histories.append(history)
                }
            }
        }
        return histories
    }
}

private enum ClientQuotaHistoryError: LocalizedError {
    case tooManySamples
    var errorDescription: String? { "本地额度采样超过读取上限，历史曲线暂不可用；原记录已保留。" }
}

extension ClaudeLocalQuota {
    /// Recover observations the client already recorded, limited to the latest
    /// organization in the file. This never assigns the file's mtime to a sample.
    static func desktopHistoryReadings(home: URL, now: Date = Date()) -> [ClientQuotaReading] {
        let url = home.appendingPathComponent("Library/Application Support/Claude/plan-usage-history.json")
        guard let data = LocalQuotaCacheFile.read(url, limit: desktopHistoryMaximumBytes),
              decodeDesktopHistory(data, now: now).state != "invalid",
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let values = root["samples"] as? [Any], values.count <= 50_000 else { return [] }
        let rows = values.compactMap { $0 as? [String: Any] }
        let latest = rows.enumerated().max { lhs, rhs in
            let before = lhs.element["t"] as? Double ?? -1, after = rhs.element["t"] as? Double ?? -1
            return before == after ? lhs.offset < rhs.offset : before < after
        }?.element
        guard let latest else { return [] }
        return rows.compactMap { row in
            guard row["org"] as? String == latest["org"] as? String,
                  let time = row["t"] as? Double, time / 1000 >= now.timeIntervalSince1970 - 30 * 24 * 60 * 60,
                  let sample = try? JSONSerialization.data(withJSONObject: ["version": root["version"]!, "samples": [row]]) else { return nil }
            let snapshot = decodeDesktopHistory(sample, now: now)
            guard snapshot.state == "available" else { return nil }
            return ClaudeCapturedQuotaProvider(snapshot: snapshot, client: .claudeDesktop).reading()
        }
    }
}
