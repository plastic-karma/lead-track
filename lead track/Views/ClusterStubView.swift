import SwiftData
import SwiftUI

/// One cluster's collapsible today-card. Folded, the cluster compresses to
/// a compact summary — plus its intention rows, which never fold. Tapping the
/// header (or its chevron) expands the cluster inline into its full card;
/// the expansion is per-cluster and transient (see `TodayClusterSections`).
/// Logging also remains reachable without expanding through Today's Log Effort.
struct ClusterStubView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let cluster: TodayGrouping.Cluster
    let runningSessions: [Session]
    /// The day the cluster describes — today, or an earlier day the header
    /// chevrons browsed to; every status reading below is anchored to it.
    let day: Date
    @Binding var isExpanded: Bool

    var body: some View {
        ZStack {
            if isExpanded {
                ClusterCardView(cluster: cluster, runningSessions: runningSessions, day: day) {
                    withAnimation(reduceMotion ? nil : .snappy) { isExpanded = false }
                }
            } else {
                ClusterCollapsedCard(cluster: cluster, day: day, isExpanded: $isExpanded)
            }
        }
    }
}

private struct ClusterCollapsedCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let cluster: TodayGrouping.Cluster
    let day: Date
    @Binding var isExpanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .snappy) { isExpanded = true }
            } label: {
                header
            }
            .buttonStyle(.plain)
            .accessibilityHint("Expand")
            if !cluster.intentions.isEmpty {
                Divider()
                if let owner = cluster.aspiration, owner.isArchived {
                    NavigationLink("View aspiration · Bring back", value: owner)
                        .font(.caption)
                        .padding(.vertical, 8)
                }
                intentionRows
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, cluster.intentions.isEmpty ? 4 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clusterCardSurface()
    }

    private var intentionRows: some View {
        DividedRows(items: cluster.intentions) { intention in
            ClusterIntentionRow(intention: intention)
        }
    }
}

// MARK: - Header

extension ClusterCollapsedCard {
    private var header: some View {
        ClusterHeaderLabel(
            aspiration: cluster.aspiration,
            soleMetric: cluster.metrics.count == 1 ? cluster.metrics.first : nil,
            bottomPadding: cluster.intentions.isEmpty ? 12 : 10
        ) {
            statusLine
            Spacer(minLength: 0)
            Image(systemName: "chevron.down")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Status Line

extension ClusterCollapsedCard {
    /// The folded cluster's reading of where the day stands.
    @ViewBuilder private var statusLine: some View {
        switch cluster.state {
        case .done:
            doneStatus
        case .resting:
            restingStatus
        case .selfFilling:
            selfFillingStatus
        case .needsYou:
            openStatus
        }
    }

    /// A remaining quantity or the count of unfinished metrics.
    private var openStatus: some View {
        Text(TodayGrouping.openSummary(for: cluster.metrics, now: day))
            .font(.caption2)
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var doneStatus: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(cluster.aspiration?.displayColor ?? .accentColor)
            Text(TodayGrouping.doneSummary(for: cluster.metrics, now: day))
                .font(.caption2)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var restingStatus: some View {
        if let date = TodayGrouping.nextGoalDate(for: cluster.metrics, now: day) {
            Text("resting until \(date.formatted(.dateTime.weekday(.wide)))")
                .font(.caption2)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// "342 kcal · fills itself from Health" — the value in rounded
    /// semibold primary ink, the provenance quiet.
    private var selfFillingStatus: some View {
        let line = if let value = selfFillingValue {
            Text(value)
                .font(.system(.caption2, design: .rounded, weight: .semibold))
                .foregroundStyle(.primary)
                + Text(" · fills itself from Health")
                .foregroundStyle(.primary)
        } else {
            Text("fills itself from Health")
                .foregroundStyle(.primary)
        }
        return line
            .font(.caption2)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The day's mirrored figure when the stub holds a single health metric;
    /// several can't share one number, so the line stays wordless.
    private var selfFillingValue: String? {
        guard cluster.metrics.count == 1, let metric = cluster.metrics.first
        else { return nil }
        let total = SessionStatistics.todayTotal(from: metric.sessions, now: day)
        return ValueFormatter.format(total, type: metric.measurementType, unit: metric.unit)
    }
}
