import Foundation
import Testing
@testable import lead_track

@MainActor
struct VaultMergeDependencyTests {
    @Test(arguments: [false, true])
    func editedSessionKeepsOnlyItsProjectAndMetric(_ editedLocally: Bool) throws {
        let date = Date(timeIntervalSince1970: 1_750_000_000)
        let metric = Metric(name: "Reading", measurementType: .count, createdAt: date)
        let project = Project(name: "Book", metric: metric, startedAt: date)
        let session = Session(project: project, startedAt: date, endedAt: date, value: 3)
        let models = VaultModels(metrics: [metric, Metric(name: "Other")], projects: [project], sessions: [session])
        var base = try VaultModelCodec.export(models)
        let projectID = try #require(project.stableID)
        let sessionID = try #require(session.stableID)
        base.records[projectID]?.path = "Projects/Current book.md"
        base.records[sessionID]?.fields["project"] = .string("[[Projects/Current book|Book]]")
        base.records[sessionID]?.fields["metric"] = .null
        var edited = base
        edited.records[sessionID]?.fields["value"] = .number(7)
        let merged = try VaultMerge.merge(
            base: base, local: editedLocally ? edited : VaultGraph(), remote: editedLocally ? VaultGraph() : edited
        )
        let restored = try VaultModelCodec.materialize(merged)
        #expect(merged.records.count == 3)
        #expect(restored.sessions.first?.value == 7)
        #expect(restored.sessions.first?.project?.metric?.stableID == metric.stableID)
        #expect(merged.records[projectID]?.path == "Projects/Current book.md")
    }

    @Test
    func newMembershipSurvivesDeletionButUnlinkedMetricStaysDeleted() throws {
        let metric = Metric(name: "Steps")
        let other = Metric(name: "Reading")
        let aspiration = Aspiration(title: "Health")
        let models = VaultModels(aspirations: [aspiration], metrics: [metric, other])
        let base = try VaultModelCodec.export(models)
        var remote = base
        remote.records = remote.records.filter { $0.value.kind != .metric }
        aspiration.metrics = [metric]
        let local = try VaultModelCodec.export(models)
        let merged = try VaultMerge.merge(base: base, local: local, remote: remote)
        let restored = try VaultModelCodec.materialize(merged)
        #expect(restored.metrics.count == 1)
        #expect(restored.aspirations.first?.metrics.first?.stableID == metric.stableID)
    }

    @Test
    func brokenRemoteParentLinkCannotRestoreDeletedMetric() throws {
        let metric = VaultRecord(id: UUID(), kind: .metric)
        let session = VaultRecord(id: UUID(), kind: .session, fields: ["metric": VaultModelLinks.linkID(metric.id)])
        let base = VaultGraph(records: [metric.id: metric, session.id: session])
        var local = base
        local.records[session.id]?.fields["value"] = .number(10)
        let remote = VaultGraph(records: [session.id: session])
        #expect(throws: VaultError.self) { try VaultMerge.merge(base: base, local: local, remote: remote) }
    }

    @Test
    func historicalPredecessorIsNotRestored() throws {
        let prior = VaultRecord(id: UUID(), kind: .intention)
        let base = VaultGraph(records: [prior.id: prior])
        var local = base
        let renewal = VaultRecord(id: UUID(), kind: .intention, fields: [
            "predecessor": VaultModelLinks.linkID(prior.id)
        ])
        local.records[renewal.id] = renewal
        let merged = try VaultMerge.merge(base: base, local: local, remote: VaultGraph())
        #expect(merged.records == [renewal.id: renewal])
    }

    @Test
    func editedCoverOwnerKeepsOnlyNeededBytes() throws {
        let cover = Aspiration(title: "Keep", imageData: Data([1]))
        let other = Aspiration(title: "Remove", imageData: Data([2]))
        let base = try VaultModelCodec.export(VaultModels(aspirations: [cover, other]))
        var local = base
        let id = try #require(cover.stableID)
        local.records[id]?.body = "An offline edit"
        let merged = try VaultMerge.merge(base: base, local: local, remote: VaultGraph())
        #expect(merged.attachments.count == 1)
        #expect(try VaultModelCodec.materialize(merged).aspirations.first?.imageData == Data([1]))
        var broken = base
        broken.attachments = [:]
        #expect(throws: VaultError.self) { try VaultMerge.merge(base: base, local: local, remote: broken) }
    }

    @Test
    func newEmbedCanRetainAnImageOnlyIfItsSourceHadTheFile() throws {
        let cover = VaultRecord(id: UUID(), kind: .aspiration, fields: ["cover": .string("[[cover.png]]")])
        let base = VaultGraph(records: [cover.id: cover], attachments: ["Attachments/cover.png": Data([1])])
        let note = VaultRecord(id: UUID(), kind: .metric, body: "See ![[cover.png]]")
        var remote = base
        remote.records[note.id] = note
        let merged = try VaultMerge.merge(base: base, local: VaultGraph(), remote: remote)
        #expect(merged.records == [note.id: note])
        #expect(merged.attachments == base.attachments)
        let broken = VaultGraph(records: [note.id: note])
        #expect(throws: VaultError.self) { try VaultMerge.merge(base: base, local: base, remote: broken) }
    }
}
