import Foundation

/// A surviving edit can still need a parent the other side deleted along with its children.
/// Resolve retained links in their original snapshots so an already broken link cannot
/// authorize restoring an old record.
struct VaultMergeDependencies {
    private let links: VaultModelLinks
    private var resolved: [String: UUID] = [:]

    private init(_ graph: VaultGraph) {
        links = VaultModelLinks(graph: graph, models: VaultModels())
    }

    static func restore(in result: inout VaultGraph, base: VaultGraph, local: VaultGraph, remote: VaultGraph) throws {
        // Daily Health data can delete many sessions. No managed relationship targets a session.
        if base.records.values.contains(where: { $0.kind != .session && result.records[$0.id] == nil }) {
            try restoreParents(in: &result, base: base, local: local, remote: remote)
        }
        try restoreAttachments(in: &result, base: base, local: local, remote: remote)
    }

    private static func restoreParents(
        in result: inout VaultGraph, base: VaultGraph, local: VaultGraph, remote: VaultGraph
    ) throws {
        var phone = Self(local)
        var vault = Self(remote)
        var pending = Array(result.records.values)
        while let child = pending.popLast() {
            let parents = try phone.parents(of: child) + vault.parents(of: child)
            for id in parents where result.records[id] == nil {
                guard let parent = local.records[id] ?? remote.records[id], parent == base.records[id] else { continue }
                result.records[id] = parent
                pending.append(parent)
            }
        }
    }

    private mutating func parents(of record: VaultRecord) throws -> [UUID] {
        guard let original = links.graph.records[record.id] else { return [] }
        var parents: [UUID] = []
        // A renewal keeps its predecessor's historical ID even after the predecessor is removed.
        for key in VaultPublicationLinks.relationshipKeys(record.kind) where key != "predecessor" {
            let retained = try Self.references(record.fields[key])
            for link in try Self.references(original.fields[key]) where retained.contains(link) {
                let id = try resolved[link] ?? links.id(.string(link))
                resolved[link] = id
                parents.append(id)
            }
        }
        return parents
    }

    private static func references(_ value: VaultValue?) throws -> Set<String> {
        guard let value, value != .null else { return [] }
        if case let .array(values) = value { return try Set(values.map(String.decodeVault)) }
        return try [String.decodeVault(value)]
    }

    private static func restoreAttachments(
        in result: inout VaultGraph, base: VaultGraph, local: VaultGraph, remote: VaultGraph
    ) throws {
        let removed = base.attachments.filter { path, _ in
            result.attachments[path] == nil && (local.attachments[path] != nil || remote.attachments[path] != nil)
        }
        guard !removed.isEmpty else { return }
        var available = result
        available.attachments.merge(removed) { current, _ in current }
        let needed = try VaultAttachmentLinks.referenced(in: available).intersection(removed.keys)
        guard !needed.isEmpty else { return }
        try checkReferences(in: local, restoring: needed, from: base)
        try checkReferences(in: remote, restoring: needed, from: base)
        for path in needed {
            result.attachments[path] = removed[path]
        }
    }

    /// Include the candidate names when scanning so short embeds like ![[cover.png]] are
    /// recognized even in a source that was missing the file.
    private static func checkReferences(
        in graph: VaultGraph, restoring paths: Set<String>, from base: VaultGraph
    ) throws {
        let missing = paths.subtracting(graph.attachments.keys)
        guard !missing.isEmpty else { return }
        var available = graph
        for path in missing {
            available.attachments[path] = base.attachments[path]
        }
        guard try VaultAttachmentLinks.referenced(in: available).isDisjoint(with: missing) else {
            throw VaultError.invalid("A note references an attachment missing from its own snapshot.")
        }
    }
}
