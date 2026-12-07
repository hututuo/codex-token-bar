import CryptoKit
import Foundation

struct TokenEvent: Identifiable {
    let id = UUID()
    let timestamp: Date
    let sessionID: String
    /// Model recorded by the latest `turn_context` before this token snapshot.
    /// Older rollouts and unknown router aliases intentionally remain nil.
    let model: String?
    let tokens: Int
    let inputTokens: Int
    let cachedInputTokens: Int
    let outputTokens: Int
    let reasoningOutputTokens: Int
    let userPrompt: String
    let assistantResponse: String

    init(
        timestamp: Date,
        sessionID: String,
        model: String? = nil,
        tokens: Int,
        inputTokens: Int,
        cachedInputTokens: Int,
        outputTokens: Int,
        reasoningOutputTokens: Int,
        userPrompt: String,
        assistantResponse: String
    ) {
        self.timestamp = timestamp
        self.sessionID = sessionID
        self.model = model
        self.tokens = tokens
        self.inputTokens = inputTokens
        self.cachedInputTokens = cachedInputTokens
        self.outputTokens = outputTokens
        self.reasoningOutputTokens = reasoningOutputTokens
        self.userPrompt = userPrompt
        self.assistantResponse = assistantResponse
    }
}

extension TokenEvent {
    /// Session caches only need numeric usage. Keeping excerpts here multiplies
    /// the live heap by every cached historical event after a precise scan.
    func strippingConversationExcerpt() -> TokenEvent {
        TokenEvent(
            timestamp: timestamp,
            sessionID: sessionID,
            model: model,
            tokens: tokens,
            inputTokens: inputTokens,
            cachedInputTokens: cachedInputTokens,
            outputTokens: outputTokens,
            reasoningOutputTokens: reasoningOutputTokens,
            userPrompt: "",
            assistantResponse: ""
        )
    }
}

struct DayUsage: Codable, Identifiable, Equatable {
    var id: Date { date }
    let date: Date
    let tokens: Int
    let calls: Int
}

struct BinUsage: Codable, Identifiable, Equatable, Sendable {
    var id: Date { start }
    let start: Date
    let tokens: Int
    let calls: Int
}

struct PluginUsage: Codable, Identifiable {
    var id: String { name }
    let name: String
    let runs: Int
}

struct TokenCacheBreakdown: Codable, Equatable, Sendable {
    let inputTokens: Int
    let cachedInputTokens: Int
    let outputTokens: Int
    let reasoningOutputTokens: Int
    let totalTokens: Int
    let calls: Int

    var uncachedInputTokens: Int {
        max(inputTokens - cachedInputTokens, 0)
    }

    var nonCachedTotalTokens: Int {
        uncachedInputTokens + outputTokens
    }

    var cacheHitRate: Double {
        guard inputTokens > 0 else { return 0 }
        return Double(cachedInputTokens) / Double(inputTokens)
    }

    static let empty = TokenCacheBreakdown(
        inputTokens: 0,
        cachedInputTokens: 0,
        outputTokens: 0,
        reasoningOutputTokens: 0,
        totalTokens: 0,
        calls: 0
    )
}

struct TokenCacheBucket: Codable, Identifiable, Equatable, Sendable {
    var id: Date { start }
    let start: Date
    let breakdown: TokenCacheBreakdown
}

/// A sparse, source-and-bucket contribution used only by shared-account
/// attribution. Verified appends increase the same row; deleted sources remain
/// protected in the monotonic ledger; new sources in the same five-minute
/// bucket get separate rows. This avoids retaining every event in memory.
struct TokenCacheAttributionEvent: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let start: Date
    let model: String?
    let breakdown: TokenCacheBreakdown
    /// Optional exact minute projection. Old snapshots and retained ledger
    /// rows without raw events keep their original five-minute precision.
    let minuteBuckets: [TokenCacheBucket]?

    init(
        id: String,
        start: Date,
        model: String? = nil,
        breakdown: TokenCacheBreakdown,
        minuteBuckets: [TokenCacheBucket]? = nil
    ) {
        self.id = id
        self.start = start
        self.model = model
        self.breakdown = breakdown
        self.minuteBuckets = minuteBuckets
    }

    static func sourceBucket(
        provenanceEpoch: String,
        sourceID: String,
        start: Date,
        model: String? = nil,
        breakdown: TokenCacheBreakdown,
        minuteBuckets: [TokenCacheBucket]? = nil
    ) -> TokenCacheAttributionEvent {
        let identity = [
            "codex-token-bar-attribution-source-bucket-v1",
            provenanceEpoch,
            sourceID,
            model ?? "unknown",
            String(Int64(start.timeIntervalSince1970.rounded())),
        ].joined(separator: "\u{1f}")
        let id = SHA256.hash(data: Data(identity.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return TokenCacheAttributionEvent(
            id: id,
            start: start,
            model: model,
            breakdown: breakdown,
            minuteBuckets: minuteBuckets
        )
    }
}

struct SessionCacheUsage: Codable, Identifiable {
    let id: String
    let title: String
    let lastUpdated: Date?
    let breakdown: TokenCacheBreakdown
}

struct TurnCacheUsage: Codable, Identifiable {
    let id: String
    let sessionID: String
    let sessionTitle: String
    let timestamp: Date
    let turnIndexInSession: Int
    let userPrompt: String
    let assistantResponse: String
    let breakdown: TokenCacheBreakdown
    let requestCount: Int
    let lowHitCount: Int
    let zeroHitCount: Int

    private enum CodingKeys: String, CodingKey {
        case id
        case sessionID
        case sessionTitle
        case timestamp
        case turnIndexInSession
        case userPrompt
        case assistantResponse
        case breakdown
        case requestCount, lowHitCount, zeroHitCount
    }

    init(
        id: String,
        sessionID: String,
        sessionTitle: String,
        timestamp: Date,
        turnIndexInSession: Int,
        userPrompt: String,
        assistantResponse: String,
        breakdown: TokenCacheBreakdown,
        requestCount: Int = 1,
        lowHitCount: Int = 0,
        zeroHitCount: Int = 0
    ) {
        self.id = id
        self.sessionID = sessionID
        self.sessionTitle = sessionTitle
        self.timestamp = timestamp
        self.turnIndexInSession = turnIndexInSession
        self.userPrompt = userPrompt
        self.assistantResponse = assistantResponse
        self.breakdown = breakdown
        self.requestCount = requestCount
        self.lowHitCount = lowHitCount
        self.zeroHitCount = zeroHitCount
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        sessionID = try container.decode(String.self, forKey: .sessionID)
        sessionTitle = try container.decode(String.self, forKey: .sessionTitle)
        timestamp = try container.decode(Date.self, forKey: .timestamp)
        turnIndexInSession = try container.decode(Int.self, forKey: .turnIndexInSession)
        userPrompt = try container.decodeIfPresent(String.self, forKey: .userPrompt) ?? ""
        assistantResponse = try container.decodeIfPresent(String.self, forKey: .assistantResponse) ?? ""
        breakdown = try container.decode(TokenCacheBreakdown.self, forKey: .breakdown)
        requestCount = try container.decodeIfPresent(Int.self, forKey: .requestCount) ?? 0
        lowHitCount = try container.decodeIfPresent(Int.self, forKey: .lowHitCount) ?? 0
        zeroHitCount = try container.decodeIfPresent(Int.self, forKey: .zeroHitCount) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(sessionID, forKey: .sessionID)
        try container.encode(sessionTitle, forKey: .sessionTitle)
        try container.encode(timestamp, forKey: .timestamp)
        try container.encode(turnIndexInSession, forKey: .turnIndexInSession)
        if !userPrompt.isEmpty {
            try container.encode(userPrompt, forKey: .userPrompt)
        }
        if !assistantResponse.isEmpty {
            try container.encode(assistantResponse, forKey: .assistantResponse)
        }
        try container.encode(breakdown, forKey: .breakdown)
        try container.encode(requestCount, forKey: .requestCount)
        try container.encode(lowHitCount, forKey: .lowHitCount)
        try container.encode(zeroHitCount, forKey: .zeroHitCount)
    }
}

struct CacheRequestUsage: Codable, Identifiable, Sendable {
    let id: String
    let timestamp: Date
    let model: String?
    let breakdown: TokenCacheBreakdown

    var isZeroHit: Bool { breakdown.inputTokens > 0 && breakdown.cachedInputTokens == 0 }
    var isLowHit: Bool { breakdown.inputTokens >= 20_000 && breakdown.cacheHitRate < 0.3 }
}

struct ModelTokenPricePeriod: Codable, Equatable, Sendable {
    let model: String?
    let start: Date?
    let breakdown: TokenCacheBreakdown
}

struct ModelTokenBreakdown: Codable, Equatable, Sendable {
    let model: String?
    let breakdown: TokenCacheBreakdown
    var pricePeriods: [ModelTokenPricePeriod]? = nil

    var pricingRows: [ModelTokenPricePeriod] {
        pricePeriods ?? [ModelTokenPricePeriod(model: model, start: nil, breakdown: breakdown)]
    }
}

/// Compact price/routing epochs preserve event-time information across a
/// lifetime or local-day aggregate. Date boundaries are UTC estimate cutovers.
struct ModelPricingKey: Hashable {
    let model: String?
    let date: Date
    init(model: String?, at date: Date) {
        self.model = model
        self.date = StandardAPIPriceSchedule.partitionStart(at: date)
    }
    func row(_ breakdown: TokenCacheBreakdown) -> ModelTokenBreakdown {
        ModelTokenBreakdown(model: model, breakdown: breakdown,
            pricePeriods: [ModelTokenPricePeriod(model: model, start: date, breakdown: breakdown)])
    }
}

/// Exact per-model usage for one local calendar day. This is a compact
/// 365-day projection produced during the existing streaming aggregation;
/// it never adds another history scan or duplicates conversation text.
struct ModelTokenBucket: Codable, Identifiable, Equatable, Sendable {
    var id: Date { start }
    let start: Date
    let modelBreakdowns: [ModelTokenBreakdown]
}

struct TokenCacheUsage: Codable {
    let total: TokenCacheBreakdown
    /// Lifetime exact usage grouped by the recorded model. An empty array
    /// means an older/approximate snapshot and must fall back to `total`.
    let modelBreakdowns: [ModelTokenBreakdown]
    /// Last 365 local calendar days, grouped by recorded model.
    let dailyModelBreakdowns: [ModelTokenBucket]
    let daily: [TokenCacheBucket]
    let hourly: [TokenCacheBucket]
    let recentBins: [TokenCacheBucket]
    var sessions: [SessionCacheUsage]
    let turns: [TurnCacheUsage]
    var rankingActiveSince: Date? = nil
    let attributionEvents: [TokenCacheAttributionEvent]
    /// False for old on-disk snapshots and approximate/state-SQLite results.
    /// Attribution must force a fresh exact scan before trusting event-level
    /// provenance from such a snapshot.
    let attributionEventsComplete: Bool
    /// True when `attributionEvents` is an exact 5-minute model/source-bucket
    /// projection from the exact index. This is intentionally independent of
    /// session/turn excerpt hydration: the 7d model-cost row can be exact while
    /// the heavier conversation detail phase is still running or superseded.
    let attributionModelBucketsComplete: Bool
    /// Persistent identity of the exact-history index generation that produced
    /// these event locators. A changed epoch means prior locators cannot be
    /// reconciled safely and attribution must fail closed.
    let attributionProvenanceEpoch: String?
    /// Monotonic exact-index generation observed by this snapshot. The
    /// synthetic-cutover owner may acknowledge safety only through this exact
    /// value after its replacement segment has been durably committed.
    let attributionGeneration: Int64?
    /// Generation of the latest distinct unsafe episode in the current
    /// provenance epoch. It remains present across refreshes and cache hits;
    /// a later false-to-true episode advances it until acknowledgement.
    let attributionUnsafeSinceGeneration: Int64?
    /// True only while the most recent complete exact-index scan still sees a
    /// rewrite or unresolved lineage ambiguity. Unlike sticky unsafe state,
    /// this clears after a clean recovery scan and gates acknowledgement.
    let attributionCurrentScanUnsafeCauseDetected: Bool
    /// True when an indexed source was non-append rebuilt during this exact
    /// lineage, migration discarded prior ledger state, or lineage identity
    /// became ambiguous. Such a snapshot remains displayable, but cannot
    /// advance a positive shared-account conclusion.
    let attributionSourceMutationDetected: Bool
    var unreportedCompactionDates: [Date]

    init(
        total: TokenCacheBreakdown,
        modelBreakdowns: [ModelTokenBreakdown] = [],
        dailyModelBreakdowns: [ModelTokenBucket] = [],
        daily: [TokenCacheBucket],
        hourly: [TokenCacheBucket],
        recentBins: [TokenCacheBucket],
        sessions: [SessionCacheUsage],
        turns: [TurnCacheUsage],
        attributionEvents: [TokenCacheAttributionEvent] = [],
        attributionEventsComplete: Bool = false,
        attributionModelBucketsComplete: Bool = false,
        attributionProvenanceEpoch: String? = nil,
        attributionGeneration: Int64? = nil,
        attributionUnsafeSinceGeneration: Int64? = nil,
        attributionCurrentScanUnsafeCauseDetected: Bool = false,
        attributionSourceMutationDetected: Bool = false,
        unreportedCompactionDates: [Date] = []
    ) {
        self.total = total
        self.modelBreakdowns = modelBreakdowns
        self.dailyModelBreakdowns = dailyModelBreakdowns
        self.daily = daily
        self.hourly = hourly
        self.recentBins = recentBins
        self.sessions = sessions
        self.turns = turns
        self.attributionEvents = attributionEvents
        self.attributionEventsComplete = attributionEventsComplete
        self.attributionModelBucketsComplete = attributionModelBucketsComplete
        self.attributionProvenanceEpoch = attributionProvenanceEpoch
        self.attributionGeneration = attributionGeneration
        self.attributionUnsafeSinceGeneration = attributionUnsafeSinceGeneration
        self.attributionCurrentScanUnsafeCauseDetected =
            attributionCurrentScanUnsafeCauseDetected
        self.attributionSourceMutationDetected = attributionSourceMutationDetected
        self.unreportedCompactionDates = unreportedCompactionDates
    }

    private enum CodingKeys: String, CodingKey {
        case total
        case modelBreakdowns
        case dailyModelBreakdowns
        case daily
        case hourly
        case recentBins
        case sessions
        case turns
        case rankingActiveSince
        case attributionEvents
        case attributionEventsComplete
        case attributionModelBucketsComplete
        case attributionProvenanceEpoch
        case attributionGeneration
        case attributionUnsafeSinceGeneration
        case attributionCurrentScanUnsafeCauseDetected
        case attributionSourceMutationDetected
        case unreportedCompactionDates
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        total = try container.decode(TokenCacheBreakdown.self, forKey: .total)
        modelBreakdowns = try container.decodeIfPresent(
            [ModelTokenBreakdown].self,
            forKey: .modelBreakdowns
        ) ?? []
        dailyModelBreakdowns = try container.decodeIfPresent(
            [ModelTokenBucket].self,
            forKey: .dailyModelBreakdowns
        ) ?? []
        daily = try container.decode([TokenCacheBucket].self, forKey: .daily)
        hourly = try container.decode([TokenCacheBucket].self, forKey: .hourly)
        recentBins = try container.decode([TokenCacheBucket].self, forKey: .recentBins)
        sessions = try container.decode([SessionCacheUsage].self, forKey: .sessions)
        turns = try container.decode([TurnCacheUsage].self, forKey: .turns)
        rankingActiveSince = try container.decodeIfPresent(Date.self, forKey: .rankingActiveSince)
        attributionEvents = try container.decodeIfPresent(
            [TokenCacheAttributionEvent].self,
            forKey: .attributionEvents
        ) ?? []
        attributionEventsComplete = try container.decodeIfPresent(
            Bool.self,
            forKey: .attributionEventsComplete
        ) ?? false
        attributionModelBucketsComplete = try container.decodeIfPresent(
            Bool.self,
            forKey: .attributionModelBucketsComplete
        ) ?? false
        attributionProvenanceEpoch = try container.decodeIfPresent(
            String.self,
            forKey: .attributionProvenanceEpoch
        )
        attributionGeneration = try container.decodeIfPresent(
            Int64.self,
            forKey: .attributionGeneration
        )
        attributionUnsafeSinceGeneration = try container.decodeIfPresent(
            Int64.self,
            forKey: .attributionUnsafeSinceGeneration
        )
        attributionCurrentScanUnsafeCauseDetected = try container.decodeIfPresent(
            Bool.self,
            forKey: .attributionCurrentScanUnsafeCauseDetected
        ) ?? false
        unreportedCompactionDates = try container.decodeIfPresent([Date].self, forKey: .unreportedCompactionDates) ?? []
        attributionSourceMutationDetected = try container.decodeIfPresent(
            Bool.self,
            forKey: .attributionSourceMutationDetected
        ) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(unreportedCompactionDates, forKey: .unreportedCompactionDates)
        try container.encode(total, forKey: .total)
        try container.encode(modelBreakdowns, forKey: .modelBreakdowns)
        try container.encode(dailyModelBreakdowns, forKey: .dailyModelBreakdowns)
        try container.encode(daily, forKey: .daily)
        try container.encode(hourly, forKey: .hourly)
        try container.encode(recentBins, forKey: .recentBins)
        try container.encode(sessions, forKey: .sessions)
        try container.encode(turns, forKey: .turns)
        try container.encodeIfPresent(rankingActiveSince, forKey: .rankingActiveSince)
        try container.encode(attributionEvents, forKey: .attributionEvents)
        try container.encode(attributionEventsComplete, forKey: .attributionEventsComplete)
        try container.encode(
            attributionModelBucketsComplete,
            forKey: .attributionModelBucketsComplete
        )
        try container.encodeIfPresent(attributionProvenanceEpoch, forKey: .attributionProvenanceEpoch)
        try container.encodeIfPresent(attributionGeneration, forKey: .attributionGeneration)
        try container.encodeIfPresent(
            attributionUnsafeSinceGeneration,
            forKey: .attributionUnsafeSinceGeneration
        )
        try container.encode(
            attributionCurrentScanUnsafeCauseDetected,
            forKey: .attributionCurrentScanUnsafeCauseDetected
        )
        try container.encode(
            attributionSourceMutationDetected,
            forKey: .attributionSourceMutationDetected
        )
    }

    static let empty = TokenCacheUsage(
        total: .empty,
        modelBreakdowns: [],
        daily: [],
        hourly: [],
        recentBins: [],
        sessions: [],
        turns: [],
        attributionEvents: [],
        attributionEventsComplete: false,
        attributionModelBucketsComplete: false,
        attributionProvenanceEpoch: nil,
        attributionGeneration: nil,
        attributionUnsafeSinceGeneration: nil,
        attributionCurrentScanUnsafeCauseDetected: false,
        attributionSourceMutationDetected: false
    )
}

struct QuotaHistoryDailyBucket: Identifiable, Equatable, Sendable {
    var id: Date { date }
    let date: Date
    let fiveHourRemainingPercent: Double?
    let sevenDayRemainingPercent: Double?
    let sampleCount: Int
    var fiveHourSampleCount: Int? = nil
    var sevenDaySampleCount: Int? = nil
    var firstObservedAt: Date? = nil
    var lastObservedAt: Date? = nil
}

/// A persisted quota row, kept separate from chart-only carry/interpolation.
struct QuotaHistoryObservation: Equatable, Sendable {
    let observedAt: Date
    let remainingPercent: Double
    let resetsAt: Date?
    let cycleID: String?

    init(
        observedAt: Date,
        remainingPercent: Double,
        resetsAt: Date?,
        cycleID: String? = nil
    ) {
        self.observedAt = observedAt
        self.remainingPercent = remainingPercent
        self.resetsAt = resetsAt
        self.cycleID = cycleID
    }
}

struct QuotaHistoryRecentBucket: Identifiable, Equatable, Sendable {
    var id: Date { start }
    let start: Date
    let fiveHourRemainingPercent: Double?
    let sevenDayRemainingPercent: Double?
    // All buckets from one projection share two contiguous backing buffers.
    // Empty slices use the standard empty buffer and retain no history storage.
    let fiveHourObservations: ArraySlice<QuotaHistoryObservation>
    let sevenDayObservations: ArraySlice<QuotaHistoryObservation>

    init(
        start: Date,
        fiveHourRemainingPercent: Double?,
        sevenDayRemainingPercent: Double?,
        fiveHourObservations: [QuotaHistoryObservation] = [],
        sevenDayObservations: [QuotaHistoryObservation] = []
    ) {
        self.start = start
        self.fiveHourRemainingPercent = fiveHourRemainingPercent
        self.sevenDayRemainingPercent = sevenDayRemainingPercent
        self.fiveHourObservations = fiveHourObservations[...]
        self.sevenDayObservations = sevenDayObservations[...]
    }

    init(start: Date, fiveHourRemainingPercent: Double?, sevenDayRemainingPercent: Double?,
         fiveHourObservationSlice: ArraySlice<QuotaHistoryObservation>,
         sevenDayObservationSlice: ArraySlice<QuotaHistoryObservation>) {
        self.start = start
        self.fiveHourRemainingPercent = fiveHourRemainingPercent
        self.sevenDayRemainingPercent = sevenDayRemainingPercent
        self.fiveHourObservations = fiveHourObservationSlice.isEmpty ? [] : fiveHourObservationSlice
        self.sevenDayObservations = sevenDayObservationSlice.isEmpty ? [] : sevenDayObservationSlice
    }
}

/// Collect observations before slicing: appending after handing out a slice would
/// copy the backing buffer for each bucket. Ranges are resolved only once at finish.
struct QuotaHistoryBucketBuilder {
    var five: [QuotaHistoryObservation] = []
    var seven: [QuotaHistoryObservation] = []
    private var buckets: [(start: Date, five: Double?, seven: Double?, fiveRange: Range<Int>, sevenRange: Range<Int>)] = []

    mutating func append(start: Date, fiveValue: Double?, sevenValue: Double?, fiveStart: Int, sevenStart: Int) {
        buckets.append((start, fiveValue, sevenValue, fiveStart..<five.count, sevenStart..<seven.count))
    }

    func finish() -> [QuotaHistoryRecentBucket] {
        buckets.map { bucket in
            QuotaHistoryRecentBucket(start: bucket.start, fiveHourRemainingPercent: bucket.five,
                sevenDayRemainingPercent: bucket.seven,
                fiveHourObservationSlice: five[bucket.fiveRange], sevenDayObservationSlice: seven[bucket.sevenRange])
        }
    }
}

struct QuotaHistorySnapshot: Equatable {
    let daily: [QuotaHistoryDailyBucket]
    let recentBins: [QuotaHistoryRecentBucket]
    let hourlyBins: [QuotaHistoryRecentBucket]
    let latest: Date?
    var actualCycles: [QuotaActualCycle] = []
    var cycleIdentity: QuotaHistoryIdentity? = nil
    var projectionVersion = QuotaActualCycleProjector.projectionVersion
    var cycleDiagnostics: [QuotaCycleDiagnosticEvent] = []
    var isStale = false

    static let empty = QuotaHistorySnapshot(daily: [], recentBins: [], hourlyBins: [], latest: nil)
}

extension Sequence where Element == TokenCacheBreakdown {
    var combined: TokenCacheBreakdown {
        reduce(.empty) { partial, breakdown in
            TokenCacheBreakdown(
                inputTokens: partial.inputTokens + breakdown.inputTokens,
                cachedInputTokens: partial.cachedInputTokens + breakdown.cachedInputTokens,
                outputTokens: partial.outputTokens + breakdown.outputTokens,
                reasoningOutputTokens: partial.reasoningOutputTokens + breakdown.reasoningOutputTokens,
                totalTokens: partial.totalTokens + breakdown.totalTokens,
                calls: partial.calls + breakdown.calls
            )
        }
    }
}

struct DashboardStats: Codable {
    let totalTokens: Int
    let peakDayTokens: Int
    let peakThreadTokens: Int
    let currentStreakDays: Int
    let longestStreakDays: Int
    let totalCalls: Int
    let totalThreads: Int
    let mostUsedReasoning: String
    let skillsExplored: Int
    let totalSkillsUsed: Int
    var totalInputTokens: Int? = nil
    var totalCachedInputTokens: Int? = nil
    var totalOutputTokens: Int? = nil
    var firstUsageAt: Date? = nil
}

extension DashboardStats {
    var lifetimeTokenBreakdown: TokenCacheBreakdown {
        TokenCacheBreakdown(
            inputTokens: max(totalInputTokens ?? 0, 0),
            cachedInputTokens: min(
                max(totalCachedInputTokens ?? 0, 0),
                max(totalInputTokens ?? 0, 0)
            ),
            outputTokens: max(totalOutputTokens ?? 0, 0),
            reasoningOutputTokens: 0,
            totalTokens: totalTokens,
            calls: totalCalls
        )
    }
}

enum DashboardUsagePrecision: String, Codable, Equatable {
    case precise
    case metadataOnly

    var hasPreciseTokenUsage: Bool {
        self == .precise
    }
}

/// Describes how far a dashboard snapshot has been materialized.  This is
/// deliberately a small, additive lineage marker: old on-disk snapshots that
/// predate it decode as `.full` below, while new producers can distinguish a
/// compact headline from settled numeric data and hydrated detail.
enum DashboardSnapshotCoverageKind: String, Codable, Equatable, Sendable {
    case summary
    case settled
    case full

    var rank: Int {
        switch self {
        case .summary: return 0
        case .settled: return 1
        case .full: return 2
        }
    }
}

extension Double {
    var percentString: String {
        guard isFinite else { return "0%" }
        return String(format: "%.0f%%", self * 100)
    }
}

struct DashboardSnapshot: Codable {
    let stats: DashboardStats
    let dailyUsage: [DayUsage]
    let recentBins: [BinUsage]
    let hourlyUsage: [BinUsage]
    let pluginUsage: [PluginUsage]
    let cacheUsage: TokenCacheUsage
    let usagePrecision: DashboardUsagePrecision
    let preciseTimeSeriesGeneratedAt: Date?
    let generatedAt: Date
    /// Successful source check time; unlike `generatedAt`, this is not a
    /// claim that token data changed during the check.
    let lastCheckedAt: Date?
    /// Newest source-data modification represented by this snapshot.
    let dataUpdatedAt: Date?
    /// Stable Codex Home identity. Optional keeps snapshots written before
    /// lineage was introduced readable and prevents an unknown legacy value
    /// from being treated as a cross-Home match.
    let homeIdentity: String?
    let coverageKind: DashboardSnapshotCoverageKind
    let observedThrough: Date?
    let settledThrough: Date?
    let exactGeneration: Int64?
    let accountingCoverage: String?

    var hasPreciseTokenUsage: Bool {
        usagePrecision.hasPreciseTokenUsage
    }

    init(
        stats: DashboardStats,
        dailyUsage: [DayUsage],
        recentBins: [BinUsage],
        hourlyUsage: [BinUsage],
        pluginUsage: [PluginUsage],
        cacheUsage: TokenCacheUsage,
        usagePrecision: DashboardUsagePrecision = .precise,
        preciseTimeSeriesGeneratedAt: Date? = nil,
        generatedAt: Date,
        lastCheckedAt: Date? = nil,
        dataUpdatedAt: Date? = nil,
        homeIdentity: String? = nil,
        coverageKind: DashboardSnapshotCoverageKind = .full,
        observedThrough: Date? = nil,
        settledThrough: Date? = nil,
        exactGeneration: Int64? = nil,
        accountingCoverage: String? = nil
    ) {
        self.stats = stats
        self.dailyUsage = dailyUsage
        self.recentBins = recentBins
        self.hourlyUsage = hourlyUsage
        self.pluginUsage = pluginUsage
        self.cacheUsage = cacheUsage
        self.usagePrecision = usagePrecision
        self.preciseTimeSeriesGeneratedAt = preciseTimeSeriesGeneratedAt
        self.generatedAt = generatedAt
        self.lastCheckedAt = lastCheckedAt
        self.dataUpdatedAt = dataUpdatedAt
        self.homeIdentity = homeIdentity
        self.coverageKind = coverageKind
        self.observedThrough = observedThrough
        self.settledThrough = settledThrough
        self.exactGeneration = exactGeneration
        self.accountingCoverage = accountingCoverage
    }

    private enum CodingKeys: String, CodingKey {
        case stats
        case dailyUsage
        case recentBins
        case hourlyUsage
        case pluginUsage
        case cacheUsage
        case usagePrecision
        case preciseTimeSeriesGeneratedAt
        case generatedAt
        case lastCheckedAt
        case dataUpdatedAt
        case homeIdentity
        case coverageKind
        case observedThrough
        case settledThrough
        case exactGeneration
        case accountingCoverage
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        stats = try container.decode(DashboardStats.self, forKey: .stats)
        dailyUsage = try container.decode([DayUsage].self, forKey: .dailyUsage)
        recentBins = try container.decode([BinUsage].self, forKey: .recentBins)
        hourlyUsage = try container.decode([BinUsage].self, forKey: .hourlyUsage)
        pluginUsage = try container.decode([PluginUsage].self, forKey: .pluginUsage)
        cacheUsage = try container.decode(TokenCacheUsage.self, forKey: .cacheUsage)
        usagePrecision = try container.decodeIfPresent(DashboardUsagePrecision.self, forKey: .usagePrecision) ?? .precise
        preciseTimeSeriesGeneratedAt = try container.decodeIfPresent(Date.self, forKey: .preciseTimeSeriesGeneratedAt)
        generatedAt = try container.decode(Date.self, forKey: .generatedAt)
        lastCheckedAt = try container.decodeIfPresent(Date.self, forKey: .lastCheckedAt)
        dataUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .dataUpdatedAt)
        homeIdentity = try container.decodeIfPresent(String.self, forKey: .homeIdentity)
        coverageKind = try container.decodeIfPresent(
            DashboardSnapshotCoverageKind.self,
            forKey: .coverageKind
        ) ?? .full
        observedThrough = try container.decodeIfPresent(Date.self, forKey: .observedThrough)
        settledThrough = try container.decodeIfPresent(Date.self, forKey: .settledThrough)
        exactGeneration = try container.decodeIfPresent(Int64.self, forKey: .exactGeneration)
        accountingCoverage = try container.decodeIfPresent(String.self, forKey: .accountingCoverage)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(stats, forKey: .stats)
        try container.encode(dailyUsage, forKey: .dailyUsage)
        try container.encode(recentBins, forKey: .recentBins)
        try container.encode(hourlyUsage, forKey: .hourlyUsage)
        try container.encode(pluginUsage, forKey: .pluginUsage)
        try container.encode(cacheUsage, forKey: .cacheUsage)
        try container.encode(usagePrecision, forKey: .usagePrecision)
        try container.encodeIfPresent(preciseTimeSeriesGeneratedAt, forKey: .preciseTimeSeriesGeneratedAt)
        try container.encode(generatedAt, forKey: .generatedAt)
        try container.encodeIfPresent(lastCheckedAt, forKey: .lastCheckedAt)
        try container.encodeIfPresent(dataUpdatedAt, forKey: .dataUpdatedAt)
        try container.encodeIfPresent(homeIdentity, forKey: .homeIdentity)
        try container.encode(coverageKind, forKey: .coverageKind)
        try container.encodeIfPresent(observedThrough, forKey: .observedThrough)
        try container.encodeIfPresent(settledThrough, forKey: .settledThrough)
        try container.encodeIfPresent(exactGeneration, forKey: .exactGeneration)
        try container.encodeIfPresent(accountingCoverage, forKey: .accountingCoverage)
    }
}

// Snapshots are immutable value graphs crossing the detached precise-loader
// task and the MainActor store. Their leaves are value types; keep the
// existing model shape while making that ownership boundary explicit.
extension DashboardSnapshot: @unchecked Sendable {}

extension Int {
    var abbreviatedTokens: String {
        let value = Double(self)
        if value >= 100_000_000 {
            return String(format: "%.1f亿", value / 100_000_000)
        }
        if value >= 10_000 {
            return String(format: "%.1f万", value / 10_000)
        }
        return "\(self)"
    }

    var millions: String {
        String(format: "%.1fM", Double(self) / 1_000_000)
    }
}
