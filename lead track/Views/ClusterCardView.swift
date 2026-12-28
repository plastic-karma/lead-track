import SwiftData
import SwiftUI

/// One aspiration's full cluster card on Today — the expanded form of every
/// collapsible cluster (see `ClusterStubView`): the aspiration is the card,
/// its metrics are rows inside it — living rows that act in place, done rows
/// resting quietly where they are — followed by this week's intentions and a
/// closing insight line. The header folds the cluster back to one line.
struct ClusterCardView: View {
    let cluster: TodayGrouping.Cluster
    let runningSessions: [Session]
    /// The day the card describes — its rows read this day's totals, and the
    /// insight line (advice for the living day) only speaks on today.
    let day: Date
    /// The header carries the rotated chevron and folds the cluster back to
    /// its stub.
    let onCollapse: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ClusterCardHeader(
                aspiration: cluster.aspiration,
                soleMetric: cluster.metrics.count == 1 ? cluster.metrics.first : nil,
                onCollapse: onCollapse
            )
            Divider()
            ClusterCardRows(
                metrics: cluster.metrics, intentions: cluster.intentions,
                archivedOwner: cluster.aspiration?.isArchived == true ? cluster.aspiration : nil,
                runningSessions: runningSessions, day: day, dividerAfterLast: insight != nil
            )
            if let reading = insight {
                ClusterInsightLine(reading: reading)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clusterCardSurface()
    }

    /// Present-tense counsel ("1m more brings today home", "resting until
    /// Monday") — meaningful only on the living day, so browsed days close
    /// on their rows alone.
    private var insight: ClusterInsight? {
        guard Calendar.current.isDateInToday(day) else { return nil }
        return ClusterInsight.make(for: cluster)
    }
}

// MARK: - Header

private struct ClusterCardHeader: View {
    let aspiration: Aspiration?
    let soleMetric: Metric?
    let onCollapse: () -> Void
    /// The full card's opening line: folds the cluster back to its stub (the
    /// rotated chevron says so). The aspiration itself is reached from the
    /// Aspirations tab, not from here.
    var body: some View {
        Button(action: onCollapse) {
            headerLabel
        }
        .buttonStyle(.plain)
        .accessibilityHint("Collapse")
    }

    private var headerLabel: some View {
        ClusterHeaderLabel(aspiration: aspiration, soleMetric: soleMetric) {
            if let why {
                Text(why)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Image(systemName: "chevron.down")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(180))
        }
    }

    private var why: String? {
        guard let aspiration else {
            return "Not serving any aspiration yet"
        }
        return aspiration.detail.isEmpty ? nil : aspiration.detail
    }
}

// MARK: - Rows

private struct ClusterCardRows: View {
    let metrics: [Metric]
    let intentions: [Intention]
    let archivedOwner: Aspiration?
    let runningSessions: [Session]
    let day: Date
    let dividerAfterLast: Bool
    /// Metric rows in their stored order — done rows fold in place, never
    /// re-sorted — then the intention rows, with an inset hairline between
    /// neighbors (and before the insight line when one closes the card).
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let owner = archivedOwner {
                NavigationLink("View aspiration · Bring back", value: owner)
                    .font(.caption)
                    .padding(.vertical, 8)
            }
            DividedRows(items: rowItems, dividerAfterLast: dividerAfterLast) { item in
                rowView(item)
            }
        }
    }

    private enum RowItem: Identifiable {
        case metric(Metric)
        case intention(Intention)

        enum ID: Hashable {
            case metric(UUID)
            case intention(UUID)
            case legacyMetric(String)
            case legacyIntention(String)
        }

        var id: ID {
            switch self {
            case let .metric(metric):
                metric.stableID.map(ID.metric) ?? .legacyMetric(metric.identityFallback)
            case let .intention(intention):
                intention.stableID.map(ID.intention) ?? .legacyIntention(intention.identityFallback)
            }
        }
    }

    private var rowItems: [RowItem] {
        metrics.map(RowItem.metric) + intentions.map(RowItem.intention)
    }

    @ViewBuilder
    private func rowView(_ item: RowItem) -> some View {
        switch item {
        case let .metric(metric):
            ClusterMetricRow(metric: metric, runningSession: runningSession(for: metric), day: day)
        case let .intention(intention):
            ClusterIntentionRow(intention: intention)
        }
    }

    private func runningSession(for metric: Metric) -> Session? {
        let id = metric.persistentModelID
        return runningSessions.first { $0.metric?.persistentModelID == id }
    }
}

// MARK: - Header Label

/// The identity half every cluster header shares — icon and uppercase title
/// in the aspiration's ink, then the caller's right side (a why line, a
/// status reading, a chevron). The unaligned pseudo-cluster stays
/// deliberately unhighlighted: its quietness is the whole nudge.
struct ClusterHeaderLabel<Trailing: View>: View {
    let aspiration: Aspiration?
    let soleMetric: Metric?
    var bottomPadding: CGFloat = 10
    @ViewBuilder var trailing: Trailing

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if typeSize >= .xxLarge {
                wrappedHeader
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        identity.fixedSize()
                        Spacer(minLength: 8)
                        HStack(spacing: 8) { trailing }.fixedSize()
                    }
                    wrappedHeader
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .padding(.top, 12)
        .padding(.bottom, bottomPadding)
        .contentShape(Rectangle())
    }

    private var wrappedHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            identity
            HStack(spacing: 8) { trailing }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var identity: some View {
        HStack(spacing: 8) {
            if let icon {
                Image(systemName: icon)
                    .font(.caption)
                    .foregroundStyle(iconTint)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.caption.weight(.semibold))
                .textCase(.uppercase)
                .kerning(0.5)
                .foregroundStyle(titleTint)
                .fixedSize(horizontal: false, vertical: true)
            if aspiration?.isArchived == true {
                Text("Set aside")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Header Identity

extension ClusterHeaderLabel {
    /// A lone unaligned metric titles its own card; several share the
    /// existing "Unaligned Effort" language.
    private var title: String {
        if let aspiration { return aspiration.title }
        guard let metric = soleMetric else { return "Unaligned Effort" }
        return metric.name
    }

    private var icon: String? {
        aspiration?.displayIcon ?? soleMetric?.displayIcon
    }

    private var iconTint: Color {
        aspiration?.displayColor ?? soleMetric?.displayColor ?? .secondary
    }

    private var titleTint: Color {
        aspiration == nil ? .secondary : .primary
    }
}

// MARK: - Surface

extension View {
    /// The cluster card's shell: the standard elevated card surface without
    /// `cardSurface()`'s uniform padding — cluster rows manage their own.
    func clusterCardSurface() -> some View {
        background { Theme.cardShape() }
    }
}
