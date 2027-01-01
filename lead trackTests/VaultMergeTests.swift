import Foundation
import Testing
@testable import lead_track

struct VaultMergeTests {
    @Test
    func mergesIndependentDescriptionAndTitleEdits() throws {
        let original = note()
        var local = original
        local.fields["title"] = .string("New title")
        var remote = original
        remote.body = "Edited in Obsidian.\n"
        let result = try VaultMerge.merge(base: graph(original), local: graph(local), remote: graph(remote))
        #expect(result.records[original.id]?.body == remote.body)
        #expect(result.records[original.id]?.fields["title"] == local.fields["title"])
    }

    @Test
    func firstConnectionUnionsUnrelatedRecords() throws {
        let local = note()
        let remote = note()
        let result = try VaultMerge.merge(base: VaultGraph(), local: graph(local), remote: graph(remote))
        #expect(result.records[local.id] == local)
        #expect(result.records[remote.id] == remote)
    }

    @Test
    func editedRecordSurvivesCompetingDeletionOnEitherSide() throws {
        let original = note()
        var edited = original
        edited.body = "Not yet pushed."
        let keepDevice = try VaultMerge.merge(base: graph(original), local: graph(edited), remote: VaultGraph())
        let keepVault = try VaultMerge.merge(base: graph(original), local: VaultGraph(), remote: graph(edited))
        #expect(keepDevice.records[original.id] == edited)
        #expect(keepVault.records[original.id] == edited)
    }

    @Test
    func competingEditsUsePhoneFieldsAndVaultPathWithoutDiscardingIndependentEdits() throws {
        let original = note()
        var local = original
        local.body = "Offline edit"
        local.fields["title"] = .string("Phone")
        var remote = original
        remote.path = "Aspirations/Renamed.md"
        remote.body = "Obsidian edit"
        remote.fields["title"] = .string("Obsidian")
        remote.fields["custom"] = .string("Preserve this")
        for base in [VaultGraph(), graph(original)] {
            let result = try VaultMerge.merge(base: base, local: graph(local), remote: graph(remote))
            let merged = try #require(result.records[original.id])
            #expect(merged.body == local.body)
            #expect(merged.fields["title"] == local.fields["title"])
            #expect(merged.path == remote.path)
            #expect(merged.fields["custom"] == remote.fields["custom"])
        }
    }

    @Test
    func concurrentMembershipChangesUseLinkedIdentities() throws {
        let aspiration = note()
        let metrics = (0 ..< 4).map { _ in VaultRecord(id: UUID(), kind: .metric) }
        let links = metrics.map { VaultModelLinks.linkID($0.id) }
        var base = graph(aspiration)
        for metric in metrics {
            base.records[metric.id] = metric
        }
        base.records[aspiration.id]?.fields["metrics"] = .array([links[0], links[1]])
        var local = base
        local.records[aspiration.id]?.fields["metrics"] = .array([links[1], links[2]])
        var remote = base
        let labeled = VaultValue.string("[[\(metrics[1].id)|A label]]")
        remote.records[aspiration.id]?.fields["metrics"] = .array([links[0], labeled, links[3]])
        let merged = try VaultMerge.merge(base: base, local: local, remote: remote)
        #expect(merged.records[aspiration.id]?.fields["metrics"] == .array([labeled, links[3], links[2]]))
    }

    @Test
    func remoteDeletionRemovesAnUnchangedLocalRecord() throws {
        let original = note()
        let result = try VaultMerge.merge(base: graph(original), local: graph(original), remote: VaultGraph())
        #expect(result.records[original.id] == nil)
    }

    @Test
    func localProjectionPreservesVaultMetadataAndRenames() {
        let projected = note()
        var baseline = projected
        baseline.path = "Aspirations/My renamed aspiration.md"
        baseline.fields["custom"] = .raw("\n  nested: user-owned")
        baseline.body = "Unnormalized Markdown.\n\n"
        var snapshot = projected
        snapshot.fields["title"] = .string("Changed in app")
        let result = VaultLocalChanges.overlay(
            snapshot: graph(snapshot),
            base: graph(baseline),
            projection: graph(projected)
        )
        #expect(result.records[baseline.id]?.path == baseline.path)
        #expect(result.records[baseline.id]?.fields["custom"] == baseline.fields["custom"])
        #expect(result.records[baseline.id]?.body == baseline.body)
        #expect(result.records[baseline.id]?.fields["title"] == snapshot.fields["title"])
    }

    @Test
    func competingPhotoEditsKeepDeviceBytes() throws {
        let path = "Attachments/photo.jpg"
        let result = try VaultMerge.merge(
            base: VaultGraph(attachments: [path: Data([1])]),
            local: VaultGraph(attachments: [path: Data([2])]),
            remote: VaultGraph(attachments: [path: Data([3])])
        )
        #expect(result.attachments[path] == Data([2]))
    }

    @Test
    func firstContactPreservesProseAliasesAndOptionalFieldsAbsentOnDevice() throws {
        var device = note()
        device.body = ""
        device.fields["aliases"] = .array([.string("Generated")])
        device.fields["archived_at"] = .null
        var remote = device
        remote.body = "A note from the vault."
        remote.fields["aliases"] = .array([.string("Used in links")])
        remote.fields["archived_at"] = .string("2026-09-01T12:00:00Z")
        let merged = try VaultMerge.merge(base: VaultGraph(), local: graph(device), remote: graph(remote))
        #expect(merged.records[device.id] == remote)
    }

    @Test
    func competingDeletionCannotAuthorizeTypeChange() {
        let original = note()
        var retyped = original
        retyped.kind = .metric
        #expect(throws: VaultError.self) {
            try VaultMerge.merge(base: graph(original), local: VaultGraph(), remote: graph(retyped))
        }
    }

    @Test
    func changingOnlyCoverBytesSurvivesOwnerDeletion() throws {
        let path = "Attachments/cover.jpg"
        var owner = note()
        owner.fields["cover"] = .string("[[\(path)]]")
        var base = graph(owner)
        base.attachments[path] = Data([1])
        var remote = base
        remote.attachments[path] = Data([2])
        let merged = try VaultMerge.merge(base: base, local: VaultGraph(), remote: remote)
        let restored = try ObsidianVaultCodec.decode(ObsidianVaultCodec.encode(merged))
        #expect(restored.records[owner.id]?.fields["cover"] == owner.fields["cover"])
        #expect(restored.attachments[path] == Data([2]))
    }

    private func note() -> VaultRecord {
        VaultRecord(
            id: UUID(),
            kind: .aspiration,
            fields: ["title": .string("Read widely")],
            body: "Original description"
        )
    }

    private func graph(_ record: VaultRecord) -> VaultGraph {
        VaultGraph(records: [record.id: record])
    }
}
