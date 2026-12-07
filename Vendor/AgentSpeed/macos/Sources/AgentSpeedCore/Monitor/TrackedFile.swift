import Foundation

/// One transcript file being followed: its reader, its parser and the last observed stat.
final class TrackedFile {
    struct SnapshotFacts {
        var source: SourceKind? = nil
        var lastLineMs: Int64? = nil
        var malformed = 0
        var unsupportedDatabase = false

        func countedSource(since dayStartMs: Int64) -> SourceKind? {
            guard let lastLineMs, lastLineMs >= dayStartMs else { return nil }
            return source
        }
    }

    var snapshotFacts = SnapshotFacts()
    let path: String
    let family: TranscriptFamily
    /// The root the file was discovered under (omp derives sub-agents from it).
    let root: String
    let fileID: FileID
    private let selectedSources: Set<SourceKind>?
    var reader: TranscriptReader
    var parser: TranscriptParser
    /// The monitor queue owns this object. Borrow the stored parser through
    /// its modify accessor instead of copying every family's parser payload
    /// out of the class merely to read the small AgentState projection.
    /// The inout helper does not mutate, cache, or retain the parser.
    var state: AgentState { Self.projectState(&parser) }

    private static func projectState(_ parser: inout TranscriptParser) -> AgentState {
        parser.state
    }
    /// Same short borrow for the optional Antigravity capability projection.
    var isUnsupported: Bool { Self.projectUnsupported(&parser) }
    private static func projectUnsupported(_ parser: inout TranscriptParser) -> Bool {
        parser.isUnsupported
    }
    /// For an Antigravity database, the `.db` with its `-wal` folded in (`FileStat.databaseStat`).
    var lastStat: FileStat
    /// A whole-file read of this file runs off the session queue (METRICS 5.3).
    var wholeReadInFlight = false
    /// The file changed again while that read ran; read once more when it completes.
    var wholeReadAgain = false
    /// Uptime of the last database read; a database is read at most once per `TranscriptSession.databaseReadIntervalNs`.
    var lastReadNs: UInt64 = 0
    /// The database changed while a read was throttled; read it once the interval has passed.
    var isDirty = false
    /// Provenance retained when a database read is deferred by its minimum read interval.
    var pendingReadContext: SourceReadContext?
    /// Provenance of a change received while a whole-file read is already in flight.
    var pendingWholeReadContext: SourceReadContext?

    init(
        path: String,
        family: TranscriptFamily,
        root: String,
        fileID: FileID,
        stat: FileStat,
        start: FileTailer.Start,
        maxLineBytes: Int = FileTailer.defaultMaxLineBytes,
        selectedSources: Set<SourceKind>? = nil
    ) {
        self.path = path
        self.family = family
        self.root = root
        self.fileID = fileID
        self.selectedSources = selectedSources
        lastStat = stat
        reader = TranscriptReader(path: path, start: start, maxLineBytes: maxLineBytes, readsHeaderFirst: family == .omp)
        parser = TranscriptParser(family: family, agentId: path, fileID: fileID, root: root, selectedSources: selectedSources)
    }

    /// Parser state restarts after truncation or replacement; the global dedupe set is kept.
    func resetParser() {
        parser = TranscriptParser(family: family, agentId: path, fileID: fileID, root: root, selectedSources: selectedSources)
    }

    @discardableResult
    func compactIdleDatabaseHistory(nowMs: Int64, nowNs: UInt64) -> Bool {
        guard family == .antigravity, !isDirty, !wholeReadInFlight, !wholeReadAgain,
              nowMs - lastStat.modifiedMs >= TranscriptSession.parserIdleMs,
              nowNs >= lastReadNs,
              nowNs - lastReadNs >= UInt64(TranscriptSession.parserIdleMs) * 1_000_000,
              reader.canCompactDatabaseHistory,
              parser.compactIdleDatabaseHistory() else { return false }
        reader.prepareDatabaseHistoryReplay()
        return true
    }

    func hasChanged(comparedTo stat: FileStat) -> Bool {
        stat.size != lastStat.size || stat.modifiedNs != lastStat.modifiedNs || stat.identity != lastStat.identity
    }
}
