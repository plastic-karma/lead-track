import SwiftUI

/// Today's title and day controls share one row above the segmented goal dial
/// and the browsed day's date. At larger text sizes the controls wrap below
/// the title. Today closes the date with a streak; past days show goal results.
/// Rest-day metrics are excluded by the same rule as `GoalSummary`.
struct DayDialView: View {
    let metrics: [Metric]
    /// How many days back the header (and the whole Today screen) is
    /// browsing — 0 is today, owned by `MetricListView` so the cluster
    /// sections read the same day.
    @Binding var daysBack: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DayDialNavigation(daysBack: $daysBack)
            DayDialHero(metrics: metrics, daysBack: daysBack)
        }
        .padding(.top, 6)
        .padding(.bottom, 2)
    }
}

// MARK: - Day navigation

private struct DayDialNavigation: View {
    @Binding var daysBack: Int

    private var isToday: Bool {
        daysBack == 0
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                title.fixedSize()
                Spacer(minLength: 8)
                controls.fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                title.fixedSize(horizontal: false, vertical: true)
                controls
            }
        }
    }

    private var title: some View {
        Text(TodayGrouping.DayLabels(daysBack: daysBack).title)
            .font(.largeTitle.bold())
            .accessibilityAddTraits(.isHeader)
    }

    private var controls: some View {
        HStack(spacing: 4) {
            if !isToday {
                Button("Back to today") { daysBack = 0 }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(minHeight: 44)
                    .accessibilityLabel("Back to today")
            }
            chevron("chevron.left", label: "Earlier day") {
                daysBack += 1
            }
            chevron("chevron.right", label: "Later day") {
                daysBack -= 1
            }
            .disabled(isToday)
            .opacity(isToday ? 0.4 : 1)
        }
    }

    private func chevron(
        _ symbol: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.footnote.weight(.semibold))
                .frame(width: 28, height: 28)
                .background(Circle().fill(Theme.chipFill))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

// MARK: - Hero row

private struct DayDialHero: View {
    let metrics: [Metric]
    let daysBack: Int

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            if !arcs.isEmpty {
                SegmentedGoalDial(arcs: arcs)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(TodayGrouping.DayLabels(daysBack: daysBack).detail)
                    .font(.title2.weight(.bold))
                    .fontDesign(.serif)
                    .tracking(-0.2)
                subtitleLine
            }
        }
    }

    /// The instant every reading below describes — today when the chevrons
    /// rest.
    private var day: Date {
        TodayGrouping.day(back: daysBack)
    }

    private var isToday: Bool {
        daysBack == 0
    }

    /// Today keeps its streak line; a browsed earlier day reads how its
    /// goals closed instead.
    @ViewBuilder private var subtitleLine: some View {
        if isToday {
            streakLine
        } else {
            pastDayLine
        }
    }
}

// MARK: - Segments

private extension DayDialHero {
    /// Metrics with an active daily target on the browsed day — one dial
    /// segment each.
    private var goalMetrics: [Metric] {
        metrics.filter {
            GoalSummary.hasDailyTarget($0) && $0.isGoalDay(on: day)
        }
    }

    private var arcs: [GoalDialArc] {
        goalMetrics.map { metric in
            GoalDialArc(
                id: metric.stableIdentity,
                tint: metric.displayColor,
                fraction: TodayGrouping.completionFraction(metric, now: day)
            )
        }
    }
}

// MARK: - Past days

private extension DayDialHero {
    /// The browsed day's quiet reading where today's streak line stands: how
    /// that day's goals closed. Days without an active goal stay bare — the
    /// date alone carries them.
    @ViewBuilder private var pastDayLine: some View {
        let summary = GoalSummary.daily(for: metrics, now: day)
        if summary.hasGoals {
            Text(summary.isComplete ? "Every goal held." : "\(summary.met) of \(summary.total) held")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
        }
    }
}

// MARK: - Streak

private extension DayDialHero {
    /// A warm one-line anchor under the date: lead with the best streak the
    /// user has going — noting when today already held — otherwise a gentle
    /// invitation to begin.
    @ViewBuilder private var streakLine: some View {
        let streak = bestStreak
        if streak >= 2 {
            HStack(spacing: 6) {
                Image(systemName: "flame.fill")
                    .font(.subheadline)
                    .foregroundStyle(Color.accentColor)
                Text(streakText(streak))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
            }
        } else {
            Text("A fresh day to begin.")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
        }
    }

    private func streakText(_ streak: Int) -> String {
        let base = "\(streak) days of showing up"
        let complete = GoalSummary.daily(for: metrics).isComplete
        return complete ? base + " — today held" : base
    }

    private var bestStreak: Int {
        metrics.map { metric in
            SessionStatistics.currentStreak(
                from: SessionStatistics.dailyTotals(from: metric.sessions),
                excludedWeekdays: metric.excludedWeekdaySet
            )
        }.max() ?? 0
    }
}
