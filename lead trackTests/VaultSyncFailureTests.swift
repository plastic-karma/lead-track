import Foundation
import Testing
@testable import lead_track

@MainActor
struct VaultSyncFailureTests {
    private let instant = Date(timeIntervalSince1970: 1_750_000_000)

    @Test
    func invalidLocalSessionFailsBeforePublication() async throws {
        let local = VaultTestLocalStore()
        let session = Session(startedAt: instant, endedAt: instant, value: -1)
        local.models = VaultModels(sessions: [session])
        let remote = VaultTestRemote()
        let persistence = VaultTestState()
        let failure = try await failure(from: makeEngine(local, remote, persistence))
        expectInvalidFailure(failure, stage: .localSnapshot)
        #expect(local.models.sessions.first === session)
        #expect(session.metric == nil)
        #expect(session.project == nil)
        #expect(session.value == -1)
        #expect(session.startedAt == instant)
        #expect(try await remote.graph().records.isEmpty)
    }

    @Test
    func danglingRemoteRelationshipFailsBeforePublication() async throws {
        let incoming = sessionStore()
        var graph = try incoming.snapshot()
        let sessionID = try #require(incoming.models.sessions.first?.stableID)
        graph.records[sessionID]?.fields["metric"] = VaultModelLinks.linkID(UUID())
        let local = VaultTestLocalStore()
        let original = try local.snapshot()
        let remote = VaultTestRemote()
        try await remote.replaceGraph(graph)
        let before = try await remote.graph()
        let persistence = VaultTestState()
        let failure = try await failure(from: makeEngine(local, remote, persistence))
        expectInvalidFailure(failure, stage: .syncSnapshot)
        #expect(try local.snapshot() == original)
        #expect(try await remote.graph() == before)
    }

    @Test
    func invalidScalarDuringCommitRetainsPublishedRecovery() async throws {
        let local = sessionStore()
        let session = try #require(local.models.sessions.first)
        let metric = try #require(session.metric)
        let remote = VaultTestRemote()
        let persistence = VaultTestState()
        await remote.beforeNextCommit {
            await MainActor.run { session.value = -1 }
        }
        let initial = try await failure(from: makeEngine(local, remote, persistence))
        expectInvalidFailure(initial, stage: .localRecheck)
        let pending = try #require(persistence.state?.pending)
        #expect(pending.published)
        #expect(persistence.state?.baseline.records.isEmpty == true)
        let published = try await remote.graph()
        let sessionID = try #require(session.stableID)
        #expect(published.records[sessionID]?.fields["metric"] == VaultModelLinks.linkID(metric.stableID))
        let recovered = try await failure(from: makeEngine(local, remote, persistence))
        expectInvalidFailure(recovered, stage: .localRecheck)
        #expect(persistence.state?.pending?.transactionID == pending.transactionID)
        #expect(local.models.sessions.first === session)
        #expect(session.metric === metric)
        #expect(session.value == -1)
        session.value = 7
        _ = try await makeEngine(local, remote, persistence).synchronize()
        #expect(persistence.state?.pending == nil)
        #expect(try await remote.graph() == published)
    }

    @Test
    func onlyLinkedMetricsKeepTheirHealthMeasurementType() async throws {
        let local = VaultTestLocalStore()
        let metric = Metric(name: "Workouts", measurementType: .duration, healthSource: .workoutMinutes)
        let manual = Metric(name: "Workouts", measurementType: .duration)
        local.models = VaultModels(metrics: [metric, manual])
        let remote = VaultTestRemote()
        let persistence = VaultTestState()
        let engine = try makeEngine(local, remote, persistence)
        _ = try await engine.synchronize()
        let id = try #require(metric.stableID)
        let manualID = try #require(manual.stableID)
        var graph = try await remote.graph()
        graph.records[id]?.fields["measurement_type"] = MeasurementType.count.vaultValue
        graph.records[id]?.body = "Updated in Obsidian"
        graph.records[manualID]?.fields["measurement_type"] = MeasurementType.count.vaultValue
        try await remote.replaceGraph(graph)
        let outcome = try await engine.synchronize()
        #expect(!outcome.needsSync)
        #expect(metric.healthSource == .workoutMinutes)
        #expect(metric.measurementType == .duration)
        #expect(metric.metricDescription == "Updated in Obsidian")
        #expect(manual.measurementType == .count)
        let published = try await remote.graph()
        #expect(published.records[id]?.fields["measurement_type"] == MeasurementType.duration.vaultValue)
        #expect(published.records[id]?.fields["health_source"] == nil)
        #expect(published.records[manualID] == graph.records[manualID])
        #expect(persistence.state?.pending == nil)
    }

    @Test
    func publishedHealthTypeChangeFromOlderJournalRecovers() async throws {
        let local = VaultTestLocalStore()
        let metric = Metric(name: "Workouts", measurementType: .duration, healthSource: .workoutMinutes)
        local.models = VaultModels(metrics: [metric])
        let remote = VaultTestRemote()
        let persistence = VaultTestState()
        _ = try await makeEngine(local, remote, persistence).synchronize()
        let id = try #require(metric.stableID)
        let original = try #require(persistence.state?.baseline)
        var target = original
        target.records[id]?.fields["measurement_type"] = MeasurementType.count.vaultValue
        target.records[id]?.body = "A published edit"
        try await remote.replaceGraph(target)
        let projection = try VaultModelCodec.export(VaultModelCodec.materialize(target))
        let snapshot = try await remote.fetch(cached: [:])
        persistence.state?.pending = VaultPendingSync(
            source: original, target: target, projection: projection, files: snapshot.files, published: true
        )
        let engine = try makeEngine(local, remote, persistence)
        let recovered = try await engine.synchronize()
        #expect(recovered.needsSync)
        #expect(persistence.state?.pending == nil)
        #expect(metric.healthSource == .workoutMinutes)
        #expect(metric.measurementType == .duration)
        #expect(metric.metricDescription == "A published edit")
        let next = try await engine.synchronize()
        #expect(!next.needsSync)
        let published = try await remote.graph()
        #expect(published.records[id]?.fields["measurement_type"] == MeasurementType.duration.vaultValue)
    }

    @Test
    func backfilledHealthMetricRejectsUnknownType() throws {
        let metric = Metric(name: "Workouts", measurementType: .duration, healthSource: .workoutMinutes)
        metric.stableID = nil
        let snapshot = try VaultLocalSnapshot(VaultModels(metrics: [metric]))
        let id = try #require(metric.stableID)
        var graph = snapshot.raw
        graph.records[id]?.fields["measurement_type"] = .string("unknown")
        #expect(throws: VaultError.self) { try snapshot.protectHealth(in: &graph) }
        graph.records[id] = nil
        try snapshot.protectHealth(in: &graph)
        #expect(graph.records.isEmpty)
    }

    @Test
    func cancellationAfterCommitKeepsPublishedJournal() async throws {
        let local = VaultTestLocalStore()
        let original = try local.snapshot()
        let remote = VaultTestRemote()
        let persistence = VaultTestState()
        await remote.beforeNextCommit {
            withUnsafeCurrentTask { $0?.cancel() }
        }
        let engine = try makeEngine(local, remote, persistence)
        let task = Task { try await engine.synchronize() }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        let pending = try #require(persistence.state?.pending)
        #expect(pending.published)
        #expect(try local.snapshot() == original)
        #expect(try await remote.graph().records == pending.target.records)
        _ = try await makeEngine(local, remote, persistence).synchronize()
        #expect(persistence.state?.pending == nil)
    }

    private func sessionStore() -> VaultTestLocalStore {
        let metric = Metric(name: "Pages", measurementType: .count, createdAt: instant)
        let session = Session(metric: metric, startedAt: instant, endedAt: instant, value: 7)
        let local = VaultTestLocalStore()
        local.models = VaultModels(metrics: [metric], sessions: [session])
        return local
    }

    private func failure(from engine: VaultSyncEngine) async throws -> VaultSyncFailure {
        var failure: VaultSyncFailure?
        do {
            _ = try await engine.synchronize()
        } catch {
            failure = try #require(error as? VaultSyncFailure)
        }
        return try #require(failure)
    }

    private func expectInvalidFailure(_ failure: VaultSyncFailure, stage: VaultSyncFailure.Stage) {
        #expect(failure.stage == stage)
        guard case .invalid = failure.underlying else {
            Issue.record("Expected the original model validation error")
            return
        }
    }
}
