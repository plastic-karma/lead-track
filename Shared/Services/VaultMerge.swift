import Foundation

/// Merge each property against the last common version. The phone breaks ties
/// (including corrected Health totals), while Obsidian owns note paths and YAML order.
struct VaultMerge {
    private let base: VaultGraph
    private let local: VaultGraph
    private let remote: VaultGraph

    static func merge(base: VaultGraph, local: VaultGraph, remote: VaultGraph) throws -> VaultGraph {
        let merger = VaultMerge(base: base, local: local, remote: remote)
        var result = VaultGraph(attachmentRoot: remote.attachmentRoot)
        for id in Set(local.records.keys).union(remote.records.keys) {
            result.records[id] = try merger.record(id)
        }
        for path in Set(local.attachments.keys).union(remote.attachments.keys) {
            result.attachments[path] = merger.choose(
                base.attachments[path], local.attachments[path], remote.attachments[path]
            )
        }
        try VaultMergeDependencies.restore(in: &result, base: base, local: local, remote: remote)
        return result
    }

    private func record(_ id: UUID) throws -> VaultRecord? {
        let ancestor = base.records[id]
        let kind = ancestor?.kind ?? local.records[id]?.kind ?? remote.records[id]?.kind
        for case let note? in [local.records[id], remote.records[id]] where note.kind != kind {
            throw VaultError.invalid("A note changed type without changing its identity: \(note.path).")
        }
        guard let device = local.records[id], let vault = remote.records[id] else {
            return try survivingRecord(id)
        }
        var result = vault
        for key in Set(device.fields.keys).union(vault.fields.keys) {
            result.fields[key] = try field(key, of: id)
        }
        // On first contact, an empty generated body carries no edit to vault prose.
        result.body = device.body == (ancestor?.body ?? "") ? vault.body : device.body
        return result
    }

    private func survivingRecord(_ id: UUID) throws -> VaultRecord? {
        let survivor = local.records[id] == nil ? remote : local
        guard let record = survivor.records[id], record == base.records[id] else { return survivor.records[id] }
        // Editing just the bytes of a cover/photo is an edit to its owner, too.
        guard let key = VaultAttachmentLinks.ownerField(record.kind),
              let path = try VaultAttachmentLinks.path(record.fields[key], graph: survivor),
              survivor.attachments[path] != base.attachments[path] else { return nil }
        return record
    }

    private func field(_ key: String, of id: UUID) throws -> VaultValue? {
        let original = base.records[id]?.fields[key]
        let device = local.records[id]?.fields[key]
        let vault = remote.records[id]?.fields[key]
        guard device != original, vault != original, device != vault else { return choose(original, device, vault) }
        if key == "aliases" { return vault }
        if base.records[id] == nil, device == .null { return vault }
        guard local.records[id]?.kind == .aspiration, key == "metrics" || key == "projects" else {
            return device ?? vault
        }
        return try membership(original, device, vault)
    }

    private func membership(_ original: VaultValue?, _ device: VaultValue?, _ vault: VaultValue?) throws -> VaultValue {
        // Resolve membership by identity so a rename or link label cannot add a duplicate.
        let previous = try members(original, in: base)
        let left = try members(device, in: local)
        let right = try members(vault, in: remote)
        let oldIDs = Set(previous.map(\.id))
        let localIDs = Set(left.map(\.id))
        let remoteIDs = Set(right.map(\.id))
        let kept = right.filter { !oldIDs.contains($0.id) || localIDs.contains($0.id) }
        let added = left.filter { !oldIDs.contains($0.id) && !remoteIDs.contains($0.id) }
        return .array((kept + added).map(\.value))
    }

    private func members(_ field: VaultValue?, in graph: VaultGraph) throws -> [(id: UUID, value: VaultValue)] {
        guard let field, field != .null else { return [] }
        guard case let .array(values) = field else { throw VaultError.invalid("Expected a relationship list") }
        let links = VaultModelLinks(graph: graph, models: VaultModels())
        return try values.map { try (links.id($0), $0) }
    }

    /// An uncontested deletion propagates. An edit competing with deletion survives.
    private func choose<Value: Equatable>(_ original: Value?, _ device: Value?, _ vault: Value?) -> Value? {
        if device == original { return vault }
        if vault == original { return device }
        return device ?? vault
    }
}
