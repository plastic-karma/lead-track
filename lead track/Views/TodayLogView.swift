import SwiftData
import SwiftUI

/// A recording route independent of the cluster expansion map. Historical
/// logs use the browsed day; opening or closing it never unfolds a cluster.
struct TodayLogButton: View {
    let daysBack: Int
    @State private var showingLog = false

    var body: some View {
        let labels = TodayGrouping.DayLabels(daysBack: daysBack)
        Button { showingLog = true } label: {
            Label(labels.logTitle, systemImage: "square.and.pencil")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
        }
        .prominentCapsuleButtonStyle()
        .tint(MetricColor.copper.prominentColor)
        .sheet(isPresented: $showingLog) {
            TodayLogView(day: daysBack == 0 ? nil : labels.date)
        }
    }
}

private struct TodayLogView: View {
    @Environment(\.dismiss) private var dismiss
    @Query(
        filter: #Predicate<Metric> { $0.archivedAt == nil && $0.healthSourceRaw == nil },
        sort: \Metric.createdAt
    ) private var metrics: [Metric]
    let day: Date?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(metrics) { metric in
                        TodayLogMetricRow(metric: metric, day: day)
                    }
                } header: {
                    Text(day ?? .now, format: .dateTime.weekday(.wide).month(.wide).day().year())
                }
            }
            .navigationTitle("Log Effort")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct TodayLogMetricRow: View {
    @Environment(\.modelContext) private var modelContext
    let metric: Metric
    let day: Date?
    @State private var showingEntry = false
    @State private var quickLogTrigger = false
    @State private var lastCountID: UUID?
    @State private var saveFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            recordButton
            if let id = lastCountID, isQuickCount {
                Button {
                    undo(id)
                } label: {
                    Label("Undo +1", systemImage: "arrow.uturn.backward")
                        .font(.subheadline.weight(.medium))
                        .frame(minHeight: 44)
                }
                .buttonStyle(.borderless)
                .padding(.leading, 42)
                .accessibilityLabel("Undo last +1 for \(metric.name)")
            }
        }
        .alert("Couldn’t save this change", isPresented: $saveFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Your previous total is unchanged. Please try again.")
        }
    }

    private var recordButton: some View {
        Button(action: record) {
            HStack(spacing: 12) {
                MetricIcon(systemName: metric.displayIcon, tint: metric.displayColor, size: 30)
                    .accessibilityHidden(true)
                description
                Spacer(minLength: 8)
                Image(systemName: isDone ? "checkmark.circle.fill" : "plus.circle")
                    .font(.title3)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showingEntry) {
            if metric.measurementType == .duration {
                DurationEntryView(metric: metric, project: nil, day: day)
            } else {
                CountEntryView(metric: metric, project: nil, day: day)
            }
        }
        .sensoryFeedback(.increase, trigger: quickLogTrigger)
    }

    private var description: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(metric.name)
                .font(.headline)
            if isQuickCount {
                Text(countSummary)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(actionTitle)
                .font(.subheadline)
                .foregroundStyle(.primary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var isQuickCount: Bool {
        metric.measurementType == .count && metric.logsOneUnitImmediately
    }

    private var countSummary: String {
        let total = SessionStatistics.todayTotal(from: metric.sessions, now: day ?? .now)
        return ValueFormatter.format(total, type: .count, unit: metric.unit) + " logged"
    }

    private var isDone: Bool {
        metric.measurementType == .binary && recorder.isDoneToday
    }

    private var actionTitle: String {
        switch metric.measurementType {
        case .duration: "Log Time"
        case .count: metric.logsOneUnitImmediately ? "Log +1" : "Log Amount"
        case .binary: isDone ? "Done · Tap to Undo" : "Mark Done"
        }
    }

    private var recorder: MetricRecorder {
        MetricRecorder(
            metric: metric, runningSession: nil, modelContext: modelContext, day: day
        ) {
            quickLogTrigger.toggle()
        }
    }

    private func record() {
        switch metric.measurementType {
        case .binary:
            recorder.toggleDone()
        case .count where metric.logsOneUnitImmediately:
            do {
                lastCountID = try recorder.logOneForUndo()
                announceTotal()
            } catch {
                saveFailed = true
            }
        default:
            showingEntry = true
        }
    }

    private func undo(_ id: UUID) {
        guard lastCountID == id else { return }
        do {
            let removed = try recorder.undoOne(id)
            lastCountID = nil
            if removed { announceTotal() }
        } catch {
            saveFailed = true
        }
    }

    private func announceTotal() {
        let date = day?.formatted(date: .abbreviated, time: .omitted) ?? "Today"
        AccessibilityNotification.Announcement("\(metric.name), \(countSummary), \(date)").post()
    }
}
