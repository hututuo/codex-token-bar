import Foundation
import Testing
@testable import AgentSpeedCore

@Suite("Antigravity idle history compaction")
struct AntigravityHistoryCompactionTests {
    typealias AG = AntigravityBlobEncoder
    let t0: Int64 = 1_792_573_200_000

    @Test func replayPreservesOwnershipAfterFIFOEvictionAndBackfillsModels() throws {
        let directory = try TempDirectory()
        let path = directory.file("conversation.db").path
        let writer = try ConversationWriter(path: path, trajectory: AG.trajectory(created: t0, uris: ["file:///w/history"]))
        try writer.step(0, type: AntigravityStep.plannerResponse, status: 3,
            AntigravityTests.plannerDone(t0, t0 + 100, output: 20, id: "owned"))
        try writer.step(1, type: AntigravityStep.plannerResponse, status: 3,
            AntigravityTests.plannerDone(t0 + 200, t0 + 300, output: 30, id: "foreign"))
        try writer.step(2, type: AntigravityStep.plannerResponse, status: 3, [0x0A, 0x05, 0x01])
        try writer.generation(0, AG.generation([99], responseModel: "gemini-3.1-flash"))
        var reader = TranscriptReader(path: path)
        var parser = TranscriptParser(family: .antigravity, agentId: path, fileID: 0)
        var deduper = Deduper(capacity: 2)
        _ = deduper.claim("foreign", for: 1)
        var upserts: [ResponseUpsert] = []
        func read() {
            let (batch, result) = reader.readDatabase()
            #expect(!result.failed)
            parser.consume(.antigravity(batch), deduper: &deduper) { upserts.append($0) }
        }
        read()
        #expect(upserts.map(\.record.key) == ["owned"])
        #expect(parser.state.phase == .idle)
        #expect(parser.state.malformedLines == 1)
        let summary = parser.state
        let copy = parser
        let firstCompaction = parser.compactIdleDatabaseHistory()
        #expect(firstCompaction)
        #expect(parser.state == summary && parser.retainedDatabaseHistoryEntryCount == 0)
        #expect(copy.retainedDatabaseHistoryEntryCount > 0, "value copies remain independent")
        let secondCompaction = parser.compactIdleDatabaseHistory()
        #expect(!secondCompaction, "compaction is idempotent")
        reader.prepareDatabaseHistoryReplay()
        #expect(reader.readsWholeFile && !reader.hasOpenConnection)

        // Evict both old keys. Replay must neither reclaim the foreign key nor
        // emit a second completion, and must not disturb these newer owners.
        _ = deduper.claim("recent-a", for: 2)
        _ = deduper.claim("recent-b", for: 2)
        upserts = []
        try writer.executor(0, AG.executor(reason: 4, lastStep: 3, model: "gemini-3.1-pro"))
        read()
        #expect(upserts.count == 1 && !upserts[0].isCompletion)
        #expect(upserts[0].record.key == "owned")
        #expect(deduper.contains("recent-a") && deduper.contains("recent-b"))
        #expect(!deduper.contains("foreign") && !deduper.contains("owned"))
        #expect(parser.state.malformedLines == 1, "full replay rebuilds diagnostics instead of adding them twice")

        #expect(upserts[0].record.model == "gemini-3.1-pro", "full replay backfills late executor metadata")
        // Ordinary incremental metadata after restoration can still correct an old model.
        upserts = []
        try writer.generation(1, AG.generation([0], responseModel: "gemini-3.1-flash"))
        read()
        #expect(upserts.count == 1 && !upserts[0].isCompletion && upserts[0].record.model == "gemini-3.1-flash")
        upserts = []
        try writer.generation(2, AG.generation([3], responseModel: "gemini-3.1-pro"))
        try writer.step(3, type: AntigravityStep.plannerResponse, status: 3,
            AntigravityTests.plannerDone(t0 + 400, t0 + 500, output: 40, id: "new"))
        read()
        #expect(upserts.count == 1 && upserts[0].isCompletion && upserts[0].record.key == "new")
        #expect(upserts[0].record.model == "gemini-3.1-pro")
        let reCompacted = parser.compactIdleDatabaseHistory()
        #expect(reCompacted)
        reader.prepareDatabaseHistoryReplay()
        upserts = []
        read()
        #expect(upserts.count == 2 && upserts.allSatisfy { !$0.isCompletion })
        #expect(!upserts.contains { $0.record.key == "foreign" })
        try writer.close()
    }

    @Test func idleWindowAndPendingOrOpenWorkPreventPrematureCompaction() throws {
        let directory = try TempDirectory()
        let path = directory.file("conversation.db").path
        let writer = try ConversationWriter(path: path, trajectory: AG.trajectory(created: t0))
        try writer.step(0, type: AntigravityStep.plannerResponse, status: 8, AG.step(created: t0))
        // A later terminal row makes the phase idle, but the earlier row is still open.
        try writer.step(1, type: AntigravityStep.plannerResponse, status: 3,
            AntigravityTests.plannerDone(t0 + 10, t0 + 20, output: 20, id: "done"))
        let file = TrackedFile(path: path, family: .antigravity, root: directory.path, fileID: 0,
            stat: try #require(FileStat.databaseStat(path)), start: .beginning)
        var deduper = Deduper()
        func read() {
            let (batch, result) = file.reader.readDatabase()
            if result.didReset { file.resetParser() }
            file.parser.consume(.antigravity(batch), deduper: &deduper) { _ in }
            file.lastStat = result.stat!
        }
        read()
        let quietNs = UInt64(TranscriptSession.parserIdleMs) * 1_000_000
        var quietMs = file.lastStat.modifiedMs + TranscriptSession.parserIdleMs
        #expect(file.state.phase == .idle)
        #expect(!file.compactIdleDatabaseHistory(nowMs: quietMs, nowNs: quietNs))
        try writer.update(0, status: 3, AntigravityTests.plannerDone(t0, t0 + 5, output: 10, id: "earlier"))
        read()
        quietMs = file.lastStat.modifiedMs + TranscriptSession.parserIdleMs
        #expect(!file.compactIdleDatabaseHistory(nowMs: quietMs - 1, nowNs: quietNs))
        #expect(!file.compactIdleDatabaseHistory(nowMs: quietMs, nowNs: quietNs - 1))
        file.isDirty = true
        #expect(!file.compactIdleDatabaseHistory(nowMs: quietMs, nowNs: quietNs))
        file.isDirty = false
        file.wholeReadInFlight = true
        #expect(!file.compactIdleDatabaseHistory(nowMs: quietMs, nowNs: quietNs))
        file.wholeReadInFlight = false
        #expect(file.compactIdleDatabaseHistory(nowMs: quietMs, nowNs: quietNs))
        let summary = file.state
        // No batch / unsupported data must leave the summary and replay requirement intact.
        file.parser.consume(.antigravity(nil), deduper: &deduper) { _ in }
        file.parser.consume(.antigravity(AntigravityBatch(unsupported: true)), deduper: &deduper) { _ in }
        #expect(file.state == summary && file.parser.isHistoryCompacted && file.isUnsupported)
        try writer.close()

        // Replacing the inode is still a real reset, not a replay of previous ownership.
        try FileManager.default.moveItem(atPath: path, toPath: path + ".old")
        let replacement = try ConversationWriter(path: path, trajectory: AG.trajectory(created: t0 + 1000))
        try replacement.step(0, type: AntigravityStep.plannerResponse, status: 3,
            AntigravityTests.plannerDone(t0 + 1000, t0 + 1100, output: 99, id: "replacement"))
        let (batch, result) = file.reader.readDatabase()
        #expect(result.didReset)
        file.resetParser()
        var output: [ResponseUpsert] = []
        file.parser.consume(.antigravity(batch), deduper: &deduper) { output.append($0) }
        #expect(output.count == 1 && output[0].isCompletion && output[0].record.key == "replacement")
        try replacement.close()
    }
    @Test func sessionLeavesUnchangedHistoryDormantAndReplaysChangedWALOffQueue() throws {
        let directory = try TempDirectory()
        let store = directory.file("antigravity")
        let folder = store.appendingPathComponent("conversations")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("4f0e0d0c-0b0a-4908-8706-050403020100.db").path
        let writer = try ConversationWriter(path: path, trajectory: AG.trajectory(created: t0))
        try writer.step(0, type: AntigravityStep.plannerResponse, status: 3,
            AntigravityTests.plannerDone(t0, t0 + 100, output: 20, id: "old"))
        let session = AntigravityTests.session(store: store, clock: t0 + 60_000)
        _ = session.seed(todayStartMs: t0)
        #expect(session.responses.count == 1)
        let quietMs = try #require(FileStat.databaseStat(path)).modifiedMs + TranscriptSession.parserIdleMs
        let quietNs = DispatchTime.now().uptimeNanoseconds + UInt64(TranscriptSession.parserIdleMs) * 1_000_000
        #expect(session.compactIdleDatabaseHistories(nowMs: quietMs, nowNs: quietNs) == 1)
        #expect(session.openDatabaseCount == 0)
        var jobs: [WholeFileRead] = []
        session.wholeFileReads = { jobs.append($0) }
        let resolved = try #require(realpath(path, nil))
        let canonical = String(cString: resolved)
        free(resolved)
        #expect(!session.handleChanges(atCanonicalPaths: [canonical]))
        #expect(jobs.isEmpty)
        try writer.step(1, type: AntigravityStep.plannerResponse, status: 3,
            AntigravityTests.plannerDone(t0 + 200, t0 + 300, output: 30, id: "new"))
        #expect(!session.handleChanges(atCanonicalPaths: [canonical + "-wal"]))
        #expect(jobs.count == 1)
        session.completeWholeFileRead(try #require(jobs.first).perform())
        #expect(Set(session.responses.map(\.key)) == ["old", "new"])
        let (output, events) = session.advance(nowMs: t0 + 60_000, todayStartMs: t0, emitsEvents: true)
        #expect(output.today.output == 50, "replay replaces prior contributions without billing them twice")
        #expect(events.count == 1, "only the newly appended response completes")
        try writer.close()
    }

}
