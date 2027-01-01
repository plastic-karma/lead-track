import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import lead_track

extension GitHubVaultClientTests {
    @Test
    func recognizesPublicationAfterAnotherCommit() async throws {
        typealias Fixture = GitHubVaultFixture
        let transactionID = UUID()
        let marker = "LeadStone-Transaction: \(transactionID.uuidString)"
        let published = String(repeating: "3", count: 40)
        let replies = try Fixture.headReplies() + Fixture.treeReplies([]) + [
            Fixture.commitReply(published),
            historyReply(Fixture.other, parents: [published], message: "Later edit"),
            historyReply(published, parents: [Fixture.head], message: "Sync LeadStone vault\n\n\(marker)\n")
        ]
        let session = GitHubVaultStub.session(replies: replies)
        defer { session.invalidateAndCancel() }
        let client = Fixture.client(session)
        let snapshot = VaultRemoteSnapshot(headSHA: Fixture.head, treeSHA: Fixture.root, files: [:])
        let changes = [VaultFileChange(path: "new.md", data: Data("private".utf8))]
        _ = try await client.commit(changes: changes, onto: snapshot, transactionID: transactionID)
        let input = try Fixture.mutationInput(GitHubVaultStub.recordedRequests.last)
        #expect(input["message"] as? [String: String] == ["headline": "Sync LeadStone vault", "body": marker])
        let found = try await client.didPublish(
            transactionID: transactionID, after: Fixture.head, through: Fixture.other
        )
        #expect(found)
        #expect(GitHubVaultStub.remainingReplies == 0)
    }

    @Test
    func laterMarkerDoesNotProveUnrelatedBranchAdvance() async throws {
        typealias Fixture = GitHubVaultFixture
        let transactionID = UUID()
        let unrelated = String(repeating: "4", count: 40)
        let message = "Sync LeadStone vault\n\nLeadStone-Transaction: \(transactionID.uuidString)"
        let session = try GitHubVaultStub.session(replies: [
            historyReply(Fixture.other, parents: [unrelated], message: message),
            historyReply(unrelated, parents: [Fixture.head], message: "Unrelated edit")
        ])
        defer { session.invalidateAndCancel() }
        let found = try await Fixture.client(session).didPublish(
            transactionID: transactionID, after: Fixture.head, through: Fixture.other
        )
        #expect(!found)
        #expect(GitHubVaultStub.remainingReplies == 0)
    }

    private func historyReply(_ sha: String, parents: [String], message: String) throws -> GitHubVaultStub.Reply {
        try .init("/commits/\(sha)", [
            "sha": sha, "tree": ["sha": GitHubVaultFixture.root],
            "parents": parents.map { ["sha": $0] }, "message": message
        ])
    }
}
