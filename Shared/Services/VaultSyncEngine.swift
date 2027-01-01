import Foundation

/// The phone is the only GitHub writer in the app family. SwiftData still serves
/// every offline read/write; this engine reconciles snapshots, never replaces it.
@MainActor
final class VaultSyncEngine {
    private let remote: any VaultRemote
    private let store: any VaultLocalStore
    private let persistence: any VaultStatePersistence
    private let configuration: VaultConfiguration
    private var state: VaultSyncState
    private var running = false

    init(
        configuration: VaultConfiguration, remote: any VaultRemote,
        store: any VaultLocalStore, persistence: any VaultStatePersistence
    ) throws {
        self.remote = remote
        self.store = store
        self.persistence = persistence
        self.configuration = try configuration.validated()
        state = try persistence.load(destination: self.configuration.identity)
    }

    func synchronize() async throws -> VaultSyncOutcome {
        guard !running else { throw VaultError.conflict("A vault sync is already in progress.") }
        running = true
        defer { running = false }
        try Task.checkCancellation()
        do {
            if state.pending?.published == true {
                var outcome = try finish()
                outcome.needsSync = true
                return outcome
            }
            return try await synchronizeBranch()
        } catch VaultError.branchChanged {
            // GitHub rejected the conditional write. Refetch after the normal debounce.
            state.pending = nil
            try persistence.save(state)
            return VaultSyncOutcome(needsSync: true)
        } catch let failure as VaultSyncFailure {
            // The optimistic apply guard found a newer save. Recheck the published
            // transaction on the next pass without publishing it a second time.
            guard failure.stage == .localApply, case .conflict = failure.underlying else { throw failure }
            return VaultSyncOutcome(needsSync: true)
        }
    }

    private func synchronizeBranch() async throws -> VaultSyncOutcome {
        let snapshot = try await fetchSnapshot()
        try Task.checkCancellation()
        let remoteGraph = try ObsidianVaultCodec.decode(snapshot.files.mapValues(\.data), folder: configuration.folder)
        try checkTrackedNotes(remoteGraph, snapshot: snapshot, tracked: state.baseline)
        if var pending = state.pending, pending.target == remoteGraph {
            pending.files = snapshot.files
            pending.published = true
            state.pending = pending
            try persistence.save(state)
            return try finish()
        }
        try await recoverPublication(before: snapshot, remoteGraph: remoteGraph)
        return try await reconcile(remoteGraph, snapshot: snapshot)
    }

    private func recoverPublication(before snapshot: VaultRemoteSnapshot, remoteGraph: VaultGraph) async throws {
        // Only a confirmed publication lets us treat a subsequent remote deletion
        // as a deletion of a new local record. Older journals lack this evidence.
        guard let pending = state.pending, let head = pending.expectedHead, head != snapshot.headSHA,
              try await remote.didPublish(transactionID: pending.transactionID, after: head, through: snapshot.headSHA)
        else { return }
        try checkTrackedNotes(remoteGraph, snapshot: snapshot, tracked: pending.target)
        // Acknowledge before attempting another write, so a second interruption
        // or a rejected write cannot lose the recovered common ancestor.
        state.pending?.published = true
        try persistence.save(state)
        _ = try finish()
    }

    private func fetchSnapshot() async throws -> VaultRemoteSnapshot {
        var cached = state.files
        for (path, file) in state.pending?.files ?? [:]
            where (cached[path]?.sha ?? "").isEmpty && !file.sha.isEmpty
        {
            cached[path] = file
        }
        let snapshot = try await remote.fetch(cached: cached)
        // Cache immutable blobs independently of merge history. A conflict or
        // interrupted publication must not discard a completed download.
        if state.files != snapshot.files {
            var downloaded = state
            downloaded.files = snapshot.files
            try persistence.save(downloaded)
            state = downloaded
        }
        return snapshot
    }

    private func checkTrackedNotes(
        _ graph: VaultGraph, snapshot: VaultRemoteSnapshot, tracked: VaultGraph
    ) throws {
        for record in tracked.records.values
            where graph.records[record.id] == nil && snapshot.files[record.path] != nil
        {
            throw VaultError.invalid(
                "A synced note lost or changed its LeadStone identity: \(record.path). "
                    + "Restore its frontmatter, or delete the file to remove the record."
            )
        }
    }

    private func reconcile(
        _ remoteGraph: VaultGraph, snapshot: VaultRemoteSnapshot
    ) async throws -> VaultSyncOutcome {
        let local = try atStage(.localSnapshot) { try capture() }
        let target = try atStage(.syncSnapshot) {
            let merged = try local.snapshot.merge(
                base: state.baseline,
                normalized: local.normalized,
                remote: remoteGraph
            )
            return try VaultPublicationLinks.rewrite(merged, folder: configuration.folder)
        }
        let projection = try atStage(.syncSnapshot) {
            try VaultModelCodec.export(VaultModelCodec.materialize(target))
        }
        let plan = try VaultSyncPlan(graph: target, remoteGraph: remoteGraph, snapshot: snapshot)
        let pending = VaultPendingSync(
            source: local.normalized, target: target, projection: projection, files: plan.files,
            published: plan.changes.isEmpty, expectedHead: snapshot.headSHA
        )
        state.pending = pending
        try persistence.save(state)
        try Task.checkCancellation()
        if !plan.changes.isEmpty {
            _ = try await remote.commit(changes: plan.changes, onto: snapshot, transactionID: pending.transactionID)
            state.pending?.published = true
            try persistence.save(state)
        }
        return try finish()
    }

    private func finish() throws -> VaultSyncOutcome {
        try Task.checkCancellation()
        guard let pending = state.pending else { return VaultSyncOutcome(date: state.lastSyncedAt) }
        if try store.appliedTransaction(destination: state.destination) == pending.transactionID {
            try acknowledge(pending)
            return VaultSyncOutcome(needsSync: true, date: state.lastSyncedAt)
        }
        let current = try atStage(.localRecheck) { try capture() }
        let result = try atStage(.localApply) {
            let merged = try current.snapshot.merge(
                base: pending.source, normalized: current.normalized, remote: pending.target
            )
            if merged != current.normalized {
                let transaction = VaultApplyTransaction(id: pending.transactionID, destination: state.destination)
                try store.apply(merged, expecting: current.snapshot.raw, transaction: transaction)
            }
            return merged
        }
        try acknowledge(pending)
        return VaultSyncOutcome(needsSync: result != pending.target, date: state.lastSyncedAt)
    }

    private func capture() throws -> (snapshot: VaultLocalSnapshot, normalized: VaultGraph) {
        let snapshot = try store.snapshotForSync()
        var normalized = VaultLocalChanges.overlay(
            snapshot: snapshot.raw, base: state.baseline, projection: state.projection
        )
        normalized.attachmentRoot = configuration.folder
        return (snapshot, normalized)
    }

    private func atStage<Value>(_ stage: VaultSyncFailure.Stage, _ operation: () throws -> Value) throws -> Value {
        do {
            return try operation()
        } catch let error as VaultError {
            throw VaultSyncFailure(stage: stage, underlying: error)
        }
    }

    private func acknowledge(_ pending: VaultPendingSync) throws {
        var acknowledged = state
        acknowledged.baseline = pending.target
        acknowledged.projection = pending.projection
        acknowledged.files = pending.files
        acknowledged.pending = nil
        acknowledged.lastSyncedAt = .now
        try persistence.save(acknowledged)
        state = acknowledged
    }
}
