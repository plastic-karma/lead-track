import Foundation

/// The aspiration-first arrangement of Today: metrics clustered under the
/// aspiration they serve, so the first thing read on the day screen is a
/// reason, not a number. This file holds the pure partition; the cluster
/// states and smart ordering built on it live in `TodayClusters.swift`.
/// Pure logic, unit-tested on Linux.
enum TodayGrouping {
    /// One aspiration's cluster of today-cards.
    struct Group: Identifiable {
        let aspiration: Aspiration
        let metrics: [Metric]

        var id: String {
            aspiration.stableIdentity
        }
    }

    /// Partitions `metrics` under the aspirations they serve. A metric
    /// belongs to an aspiration when the metric itself *or any of its
    /// projects* is attached (matching rollup semantics); with several
    /// candidates the first aspiration in canonical order wins, so no card
    /// is ever duplicated — a duplicate would double live timer affordances
    /// and break the day's arithmetic. Groups follow the canonical
    /// aspiration order (manual drag ranks, then creation — see
    /// `DisplayOrder.swift`), metrics keep their incoming order, and metrics
    /// serving no aspiration return in `unaligned`.
    static func groups(
        metrics: [Metric],
        aspirations: [Aspiration]
    ) -> (groups: [Group], unaligned: [Metric]) {
        let ordered = aspirations.unarchived.inDisplayOrder
        var members: [[Metric]] = Array(repeating: [], count: ordered.count)
        var unaligned: [Metric] = []
        for metric in metrics {
            if let index = ordered.firstIndex(where: { serves($0, metric: metric) }) {
                members[index].append(metric)
            } else {
                unaligned.append(metric)
            }
        }
        let groups = zip(ordered, members)
            .filter { !$0.1.isEmpty }
            .map { Group(aspiration: $0.0, metrics: $0.1) }
        return (groups, unaligned)
    }

    /// Whether the metric or any of its projects is attached to the
    /// aspiration.
    static func serves(_ aspiration: Aspiration, metric: Metric) -> Bool {
        if aspiration.metrics.contains(where: { $0 === metric }) { return true }
        return aspiration.projects.contains { $0.metric === metric }
    }

    /// The calendar day `back` days before `now` — the Today tab's browsed
    /// day, derived in one place so the header dial and the cluster sections
    /// always read the same instant.
    static func day(
        back: Int,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> Date {
        calendar.date(byAdding: .day, value: -back, to: now) ?? now
    }
}

extension TodayGrouping {
    /// Use the same calendar day in the heading, action and sheet.
    struct DayLabels {
        let daysBack: Int
        let date: Date

        init(daysBack: Int, now: Date = .now) {
            self.daysBack = daysBack
            date = TodayGrouping.day(back: daysBack, now: now)
        }

        var title: String {
            switch daysBack {
            case 0: "Today"
            case 1: "Yesterday"
            default: date.formatted(.dateTime.month(.abbreviated).day().year())
            }
        }

        var logTitle: String {
            switch daysBack {
            case 0: "Log Effort"
            case 1: "Log for yesterday"
            default: "Log for \(title)"
            }
        }

        var detail: String {
            switch daysBack {
            case 0: date.formatted(.dateTime.weekday(.wide).month(.wide).day())
            case 1: date.formatted(.dateTime.weekday(.wide).month(.wide).day().year())
            default: date.formatted(.dateTime.weekday(.wide))
            }
        }
    }
}
