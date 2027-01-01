import Foundation
import Testing
@testable import lead_track

@MainActor
struct VaultAutomaticSyncTests {
    private let local = VaultTestLocalStore()
    private let persistence = VaultTestState()
    private let remote = VaultTestRemote()

    @Test
    func correctedHealthTotalWinsWithRemoteProseAndNoRepeatWrite() async throws {
        let session = healthSession()
        let engine = try makeEngine(local, remote, persistence)
        _ = try await engine.synchronize()
        let id = try #require(session.stableID)
        var graph = try await remote.graph()
        graph.records[id]?.fields["value"] = .number(800)
        graph.records[id]?.body = "After the hike"
        graph.records[id]?.fields["custom"] = .string("outdoors")
        try await remote.replaceGraph(graph)
        session.value = 350

        let resolved = try await engine.synchronize()
        #expect(resolved.date != nil)
        #expect(!resolved.needsSync)
        #expect(persistence.state?.pending == nil)
        #expect(session.value == 350)
        #expect(session.metric?.healthSource == .activeCalories)
        let merged = try await remote.graph()
        #expect(merged.records[id]?.fields["value"] == .number(350))
        #expect(merged.records[id]?.body == "After the hike")
        #expect(merged.records[id]?.fields["custom"] == .string("outdoors"))
        try await expectStableRestart()
    }

    @Test
    func healthRefreshWhilePublishingVaultEditIsAutomaticallyQueued() async throws {
        let session = healthSession()
        let engine = try makeEngine(local, remote, persistence)
        _ = try await engine.synchronize()
        let id = try #require(session.stableID)
        var graph = try await remote.graph()
        graph.records[id]?.fields["value"] = .number(700)
        try await remote.replaceGraph(graph)
        session.metric?.name = "Move"
        await remote.beforeNextCommit {
            await MainActor.run { session.value = 450 }
        }
        let first = try await engine.synchronize()
        #expect(first.needsSync)
        #expect(session.value == 450)
        #expect(try await remote.graph().records[id]?.fields["value"] == .number(700))
        let next = try await engine.synchronize()
        #expect(!next.needsSync)
        #expect(try await remote.graph().records[id]?.fields["value"] == .number(450))
        try await expectStableRestart()
    }

    @Test
    func concurrentPushRefetchesWithoutLosingUnsyncedLocalAdditions() async throws {
        let engine = try makeEngine(local, remote, persistence)
        let note = try #require(local.models.aspirations.first)
        let remote = remote
        await remote.beforeNextCommit {
            await remote.replaceFile("Unrelated.md", data: Data("Other work".utf8))
        }
        let rejected = try await engine.synchronize()
        #expect(rejected.needsSync && rejected.date == nil)
        #expect(persistence.state?.pending == nil)
        #expect(persistence.state?.lastSyncedAt == nil)
        #expect(local.models.aspirations.first === note)
        let retry = try await engine.synchronize()
        #expect(!retry.needsSync)
        #expect(try await remote.graph().records.values.first?.body == note.detail)
        let files = try await remote.fetch(cached: [:]).files
        #expect(files["Unrelated.md"]?.data == Data("Other work".utf8))
    }

    @Test
    func interveningSaveRetriesPublishedApplyAndPreservesNewerEdit() async throws {
        let engine = try makeEngine(local, remote, persistence)
        _ = try await engine.synchronize()
        let note = try #require(local.models.aspirations.first)
        let id = try #require(note.stableID)
        var graph = try await remote.graph()
        graph.records[id]?.body = "Obsidian"
        try await remote.replaceGraph(graph)
        local.beforeNextApply = { note.detail = "Just saved" }
        let retry = try await engine.synchronize()
        #expect(retry.needsSync)
        #expect(persistence.state?.pending?.published == true)
        let recovered = try await engine.synchronize()
        #expect(recovered.needsSync)
        #expect(note.detail == "Just saved")
        let published = try await engine.synchronize()
        #expect(!published.needsSync)
        #expect(try await remote.graph().records[id]?.body == note.detail)
        try await expectStableRestart()
    }

    @Test
    func unconfirmedFirstPushAndUnrelatedCommitCannotEraseLocalRecord() async throws {
        let source = try local.snapshot()
        let file = VaultPendingSync(
            source: source, target: source, projection: source, files: [:], expectedHead: "0"
        )
        persistence.state = VaultSyncState(destination: "test/vault@main:LeadStone", pending: file)
        await remote.replaceFile("Unrelated.md", data: Data("Other work".utf8))
        let outcome = try await makeEngine(local, remote, persistence).synchronize()
        #expect(!outcome.needsSync)
        #expect(try local.snapshot() == source)
        #expect(try await remote.graph().records == source.records)
        #expect(persistence.state?.pending == nil)
    }

    @Test
    func rebuiltHealthDayCannotResurrectAnEditedOldTotal() async throws {
        let old = healthSession()
        let engine = try makeEngine(local, remote, persistence)
        _ = try await engine.synchronize()
        let id = try #require(old.stableID)
        var graph = try await remote.graph()
        graph.records[id]?.fields["value"] = .number(650)
        try await remote.replaceGraph(graph)
        let replacement = Session(metric: old.metric, startedAt: old.startedAt, endedAt: old.endedAt, value: 400)
        local.models.sessions = [replacement]
        _ = try await engine.synchronize()
        let result = try await remote.graph()
        #expect(result.records[id] == nil)
        #expect(local.models.sessions.count == 1)
        #expect(local.models.sessions.first === replacement)
        #expect(result.records.values.filter { $0.kind == .session }.count == 1)
        try await expectStableRestart()
    }

    @Test
    func confirmedUploadThenLaterRemoteEditMergesOnlyNewLocalWork() async throws {
        let note = try #require(local.models.aspirations.first)
        await remote.loseNextAcknowledgment()
        let engine = try makeEngine(local, remote, persistence)
        await #expect(throws: URLError.self) { _ = try await engine.synchronize() }
        let id = try #require(note.stableID)
        note.title = "Local edit after the push"
        var graph = try await remote.graph()
        graph.records[id]?.body = "Rewritten after publication"
        try await remote.replaceGraph(graph)
        let outcome = try await makeEngine(local, remote, persistence).synchronize()
        #expect(!outcome.needsSync)
        #expect(note.detail == "Rewritten after publication")
        let published = try await remote.graph()
        #expect(published.records[id]?.body == note.detail)
        #expect(published.records[id]?.fields["title"] == .string("Local edit after the push"))
        try await expectStableRestart()
    }

    private func healthSession() -> Session {
        let date = Date(timeIntervalSince1970: 1_750_032_000)
        let metric = Metric(name: "Active Calories", measurementType: .count, healthSource: .activeCalories)
        let session = Session(metric: metric, startedAt: date, endedAt: date, value: 500)
        local.models = VaultModels(metrics: [metric], sessions: [session])
        return session
    }

    private func expectStableRestart() async throws {
        let revision = try await remote.fetch(cached: [:]).headSHA
        let next = try await makeEngine(local, remote, persistence).synchronize()
        #expect(!next.needsSync)
        #expect(try await remote.fetch(cached: [:]).headSHA == revision)
        #expect(persistence.state?.pending == nil)
    }
}
