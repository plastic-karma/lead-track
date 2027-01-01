import Foundation

/// The Health link stays on the device. Only the exported graph enters the sync journal or vault.
struct VaultLocalSnapshot {
    let raw: VaultGraph
    private let healthMetricIDs: Set<UUID>

    init(_ models: VaultModels) throws {
        // Export assigns stable IDs to legacy metrics before we capture their links.
        raw = try VaultModelCodec.export(models)
        healthMetricIDs = Set(models.metrics.compactMap { $0.isHealthLinked ? $0.stableID : nil })
    }

    func merge(base: VaultGraph, normalized: VaultGraph, remote: VaultGraph) throws -> VaultGraph {
        var graph = try VaultMerge.merge(base: base, local: normalized, remote: remote)
        guard !healthMetricIDs.isEmpty else { return graph }
        try protectHealth(in: &graph)
        // The Health mirror removes a day or rebuilds it under a fresh ID. A competing
        // total for its old ID must not bring that day back or count it twice.
        let links = VaultModelLinks(graph: base, models: VaultModels())
        for record in base.records.values where record.kind == .session && raw.records[record.id] == nil {
            guard let incoming = graph.records[record.id], isMirroredTotal(record, links: links),
                  isUpdatedTotal(incoming, of: record) else { continue }
            graph.records[record.id] = nil
        }
        return graph
    }

    private func isUpdatedTotal(_ incoming: VaultRecord, of original: VaultRecord) -> Bool {
        guard case let .number(amount) = incoming.fields["value"], amount.isFinite, amount >= 0 else { return false }
        return ["metric", "project", "started_at", "ended_at", "countdown_duration"].allSatisfy {
            incoming.fields[$0] == original.fields[$0]
        }
    }

    private func isMirroredTotal(_ record: VaultRecord, links: VaultModelLinks) -> Bool {
        guard record.fields["started_at"] == record.fields["ended_at"],
              case .number = record.fields["value"],
              let metric = record.fields["metric"], let id = try? links.id(metric) else { return false }
        return healthMetricIDs.contains(id)
    }

    func protectHealth(in graph: inout VaultGraph) throws {
        for id in healthMetricIDs {
            guard let incoming = graph.records[id], incoming.kind == .metric,
                  let localType = raw.records[id]?.fields["measurement_type"],
                  incoming.fields["measurement_type"] != localType else { continue }
            // Reject malformed values before restoring the measurement type required by HealthKit.
            guard let value = incoming.fields["measurement_type"], (try? MeasurementType.decodeVault(value)) != nil
            else { throw VaultError.invalid("Invalid metric.measurement_type in \(incoming.path)") }
            graph.records[id]?.fields["measurement_type"] = localType
        }
    }
}
