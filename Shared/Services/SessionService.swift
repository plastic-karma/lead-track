#if canImport(ActivityKit) && !os(macOS)
import ActivityKit
#endif
import Foundation
import SwiftData

enum SessionService {
    static func activeSession(for metric: Metric) -> Session? {
        if let running = SessionCollection.runningSession(for: metric, in: metric.sessions) {
            return running
        }
        for project in metric.projects {
            if let running = SessionCollection.runningSession(for: metric, in: project.sessions) {
                return running
            }
        }
        return nil
    }

    /// Starts the metric's timer, or stops the one already running — the
    /// single toggle behind every start/stop button.
    ///
    /// The caller passes the running session it resolved from its own
    /// `@Query`, which is the same source of truth that drew the button's
    /// label. Re-deriving it here from `metric.sessions` instead would risk
    /// disagreeing with the label: that relationship can lag a sibling
    /// context's save (e.g. an auto-stop), so a stale-running array would turn
    /// a "play" tap into a stop (timer never starts) and a stale-empty one
    /// would turn a "stop" tap into a start.
    static func toggleSession(
        for metric: Metric,
        runningSession: Session?,
        in context: ModelContext
    ) {
        if let runningSession {
            stopSession(runningSession)
        } else {
            startSession(for: metric, in: context)
        }
    }

    /// `at` records when the session actually began (clamped to now), so
    /// actions queued offline — e.g. from the watch — are backdated.
    /// `countdownDuration` (seconds) makes this one session count down instead
    /// of up; nil counts up. The choice is per-start, not a metric setting.
    @discardableResult
    static func startSession(
        for metric: Metric,
        project: Project? = nil,
        in context: ModelContext,
        at timestamp: Date = .now,
        countdownDuration: TimeInterval? = nil
    ) -> Session {
        if let running = storedRunningSession(for: metric, in: context) {
            return running
        }
        let project = project ?? metric.defaultProject
        let session = Session(
            metric: metric,
            project: project,
            startedAt: min(timestamp, .now),
            countdownDuration: countdownDuration
        )
        context.insert(session)
        commit(context)
        startLiveActivity(
            metric: metric,
            project: project,
            session: session
        )
        scheduleCountdownCompletion(for: metric, session: session)
        return session
    }

    /// The metric's running session as the store sees it — the re-derivation
    /// `startSession` needs before inserting. `metric.sessions` can lag a
    /// sibling context's save (see `toggleSession`), and a phantom running
    /// entry there would make `startSession` hand it back and never start
    /// the timer, so this reads through `Session.isRunningPredicate` the way
    /// `reconcileCountdowns` and `nextCountdownEnd` already do.
    static func storedRunningSession(
        for metric: Metric,
        in context: ModelContext
    ) -> Session? {
        let descriptor = FetchDescriptor<Session>(
            predicate: Session.isRunningPredicate
        )
        let running = (try? context.fetch(descriptor)) ?? []
        return SessionCollection.runningSession(for: metric, in: running)
    }

    /// Reassigns a completed session to another project under the same metric,
    /// or to no project (top level) when `project` is nil. Returns false and
    /// makes no change if the target project belongs to a different metric.
    @discardableResult
    static func move(_ session: Session, to project: Project?) -> Bool {
        let metric = session.metric ?? session.project?.metric
        if let project, project.metric !== metric {
            return false
        }
        if session.metric == nil, let metric {
            session.metric = metric
        }
        session.project = project
        return true
    }

    /// Ends the session at `timestamp`, clamped between its start and now.
    static func stopSession(_ session: Session, at timestamp: Date = .now) {
        let endedAt = max(min(timestamp, .now), session.startedAt)
        session.endedAt = endedAt
        commit(session.modelContext)
        stopLiveActivity()
        if let metric = session.metric ?? session.project?.metric {
            cancelCountdownIfStoppedEarly(metric, session: session, endedAt: endedAt)
            rescheduleNotifications(for: metric)
        }
    }

    /// Commits a recording to the store right away instead of leaving it to
    /// SwiftData's autosave, which can run many seconds later. The Today
    /// rings, day dial, and cluster arrangement derive from
    /// `metric.sessions`, and observers of that to-many relationship only
    /// re-render once the context saves — deferred to autosave, a met goal
    /// kept looking unmet for up to ~15 seconds. Saving here also fires the
    /// `didSave` hooks (watch snapshot push, countdown rearm) the moment the
    /// user records.
    private static func commit(_ context: ModelContext?) {
        guard let context, context.hasChanges else { return }
        do {
            try context.save()
        } catch {
            StoreLog.error("Recording save failed: \(error)")
        }
    }

    /// Stops every countdown timer whose target has already elapsed, recording
    /// it as ending at exactly its countdown length — so a countdown turns
    /// itself off even if the user never comes back to press stop. Returns
    /// whether anything changed, so callers can persist and refresh.
    @discardableResult
    static func reconcileCountdowns(
        in context: ModelContext,
        now: Date = .now
    ) -> Bool {
        let descriptor = FetchDescriptor<Session>(
            predicate: Session.isRunningPredicate
        )
        guard let running = try? context.fetch(descriptor) else { return false }
        var changed = false
        for session in running {
            guard let end = session.countdownInterval?.upperBound,
                  now >= end
            else { continue }
            stopSession(session, at: end)
            changed = true
        }
        return changed
    }

    /// The soonest instant a running countdown will reach zero, or nil if none
    /// is running — used to schedule the next auto-stop.
    static func nextCountdownEnd(in context: ModelContext) -> Date? {
        let descriptor = FetchDescriptor<Session>(
            predicate: Session.isRunningPredicate
        )
        guard let running = try? context.fetch(descriptor) else { return nil }
        return running
            .compactMap { $0.countdownInterval?.upperBound }
            .min()
    }

    /// Marks today done for a binary metric, or clears it when the day was
    /// already done — the toggle behind the check-off button. Binary metrics
    /// keep at most one completed session per day; `at` lets watch actions
    /// backdate to when the user tapped. Returns the resulting done state.
    @discardableResult
    static func toggleBinaryDay(
        for metric: Metric,
        in context: ModelContext,
        at timestamp: Date = .now
    ) -> Bool {
        let logged = min(timestamp, .now)
        let today: [Session]
        do {
            today = try completedSessions(for: metric, on: logged, in: context)
        } catch {
            StoreLog.error("Binary day fetch failed: \(error)")
            return false
        }
        guard today.isEmpty else {
            for session in today {
                context.delete(session)
            }
            commit(context)
            rescheduleNotifications(for: metric)
            return false
        }
        let session = Session(
            metric: metric,
            project: metric.defaultProject,
            startedAt: logged,
            endedAt: logged,
            value: 1
        )
        context.insert(session)
        commit(context)
        rescheduleNotifications(for: metric)
        return true
    }

    /// Whether the store contains a completed recording for this metric on
    /// the requested day. Fetching through the supplied context avoids stale
    /// `metric.sessions` relationships when an app intent and the app save in
    /// separate contexts.
    static func isBinaryDayDone(
        for metric: Metric,
        in context: ModelContext,
        at timestamp: Date = .now
    ) throws -> Bool {
        let sessions = try completedSessions(
            for: metric,
            on: timestamp,
            in: context
        )
        return !sessions.isEmpty
    }

    private static func completedSessions(
        for metric: Metric,
        on timestamp: Date,
        in context: ModelContext
    ) throws -> [Session] {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: timestamp)
        guard let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart)
        else { return [] }
        let metricID = metric.persistentModelID
        let descriptor = FetchDescriptor<Session>(
            predicate: #Predicate {
                $0.metric?.persistentModelID == metricID
                    && $0.endedAt != nil
                    && $0.startedAt >= dayStart
                    && $0.startedAt < dayEnd
            }
        )
        return try context.fetch(descriptor)
    }

    @discardableResult
    static func logDuration(
        _ duration: TimeInterval,
        startedAt: Date,
        for metric: Metric,
        project: Project? = nil,
        in context: ModelContext
    ) -> Session {
        let project = project ?? metric.defaultProject
        let session = Session(
            metric: metric,
            project: project,
            startedAt: startedAt,
            endedAt: startedAt.addingTimeInterval(duration)
        )
        context.insert(session)
        commit(context)
        rescheduleNotifications(for: metric)
        return session
    }

    static func stopSession(for metric: Metric, at timestamp: Date = .now) {
        guard let running = activeSession(for: metric) else { return }
        stopSession(running, at: timestamp)
    }

    private static func rescheduleNotifications(
        for metric: Metric
    ) {
        // Overlay builds compile this out: scheduling needs a real app
        // bundle, which the SwiftPM test process doesn't have.
        #if canImport(UserNotifications) && !LEADTRACK_OVERLAY
        NotificationService.rescheduleMetric(metric)
        #endif
    }

    /// Schedules the "time's up" alert for a countdown session; no-ops for a
    /// count-up session, whose `countdownInterval` is nil.
    private static func scheduleCountdownCompletion(
        for metric: Metric,
        session: Session
    ) {
        #if canImport(UserNotifications) && !LEADTRACK_OVERLAY
        guard let end = session.countdownInterval?.upperBound else { return }
        NotificationService.scheduleCountdownCompletion(for: metric, endsAt: end)
        #endif
    }

    /// Clears a pending countdown alert when the user stops before it fires;
    /// a countdown that runs to zero keeps its alert.
    private static func cancelCountdownIfStoppedEarly(
        _ metric: Metric,
        session: Session,
        endedAt: Date
    ) {
        #if canImport(UserNotifications) && !LEADTRACK_OVERLAY
        guard let end = session.countdownInterval?.upperBound,
              endedAt < end
        else { return }
        NotificationService.cancelCountdown(for: metric)
        #endif
    }

    // MARK: - Live Activity

    /// Aligns the Live Activity with the store. Sessions started from the
    /// watch while the app was backgrounded can't show one immediately (the
    /// system only lets foreground apps start Live Activities), so the app
    /// calls this whenever it becomes active.
    static func syncLiveActivity(in context: ModelContext) {
        #if canImport(ActivityKit) && !os(macOS)
        let descriptor = FetchDescriptor<Session>(
            predicate: Session.isRunningPredicate
        )
        guard let sessions = try? context.fetch(descriptor),
              let running = SessionCollection.runningSession(in: sessions),
              let metric = running.metric ?? running.project?.metric
        else {
            stopLiveActivity()
            return
        }
        let attributes = liveActivityAttributes(metric: metric, project: running.project, session: running)
        let matches = Activity<TimerActivityAttributes>.activities.contains {
            $0.attributes == attributes && $0.content.state.startedAt == running.startedAt
        }
        guard !matches else { return }
        stopLiveActivity()
        startLiveActivity(
            metric: metric,
            project: running.project,
            session: running
        )
        #endif
    }

    private static func startLiveActivity(
        metric: Metric,
        project: Project?,
        session: Session
    ) {
        #if canImport(ActivityKit) && !os(macOS)
        let attributes = liveActivityAttributes(metric: metric, project: project, session: session)
        let state = TimerActivityAttributes.ContentState(
            startedAt: session.startedAt
        )
        let content = ActivityContent(
            state: state,
            staleDate: nil
        )
        _ = try? Activity.request(
            attributes: attributes,
            content: content,
            pushType: nil
        )
        #endif
    }

    #if canImport(ActivityKit) && !os(macOS)
    private static func liveActivityAttributes(
        metric: Metric, project: Project?, session: Session
    ) -> TimerActivityAttributes {
        TimerActivityAttributes(
            metricName: metric.name,
            metricID: metric.stableID?.uuidString,
            projectName: project?.name,
            icon: metric.displayIcon,
            colorName: metric.colorName,
            countdownDuration: session.countdownDuration
        )
    }
    #endif

    private static func stopLiveActivity() {
        #if canImport(ActivityKit) && !os(macOS)
        // End exactly the activities that exist now: the task runs later,
        // with no ordering guarantee, and must not sweep up an activity a
        // quick follow-up start created in the meantime.
        let activities = Activity<TimerActivityAttributes>.activities
        Task {
            for activity in activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        #endif
    }
}

// MARK: - Count recording

extension SessionService {
    @discardableResult
    static func logCount(
        _ value: Double,
        for metric: Metric,
        project: Project? = nil,
        in context: ModelContext,
        at timestamp: Date = .now
    ) -> Session {
        let session = countSession(value, for: metric, project: project, at: timestamp)
        context.insert(session)
        commit(context)
        rescheduleNotifications(for: metric)
        return session
    }

    private static func countSession(
        _ value: Double,
        for metric: Metric,
        project: Project?,
        at timestamp: Date
    ) -> Session {
        let logged = min(timestamp, .now)
        return Session(
            metric: metric,
            project: project ?? metric.defaultProject,
            startedAt: logged,
            endedAt: logged,
            value: value
        )
    }

    /// Only offer Undo after a successful save. A failed insert must not
    /// linger in the context and be retried by a later autosave.
    static func logQuickCount(
        for metric: Metric,
        in context: ModelContext,
        at timestamp: Date
    ) throws -> UUID? {
        let session = countSession(1, for: metric, project: nil, at: timestamp)
        context.insert(session)
        do {
            try context.save()
        } catch {
            context.delete(session)
            throw error
        }
        rescheduleNotifications(for: metric)
        return session.stableID
    }

    /// Limit Undo to the exact +1 for this metric on the displayed day.
    /// A second press or an intervening edit must never consume another log.
    static func undoQuickCount(
        _ id: UUID,
        for metric: Metric,
        in context: ModelContext,
        at timestamp: Date
    ) throws -> Bool {
        let entries = try completedSessions(for: metric, on: timestamp, in: context)
        guard let entry = entries.first(where: { $0.stableID == id && $0.value == 1 }) else { return false }
        // Isolate this deletion so a rollback cannot discard other pending edits.
        if context.hasChanges { try context.save() }
        context.delete(entry)
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        rescheduleNotifications(for: metric)
        return true
    }
}
