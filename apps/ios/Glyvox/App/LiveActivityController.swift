import ActivityKit
import Foundation
import UIKit

/// Keeps one Live Activity in step with a keyboard session, a dictation or a long recording,
/// so the open microphone is always visible outside the app. The whole app shares one: a kept
/// dictation can be tried again during a long recording, and then the recording is shown.
@MainActor
final class LiveActivityController {
    typealias Content = DictationActivityAttributes.ContentState

    /// How long an activity counts as current without word from Glyvox. iOS then draws it as
    /// out of date, which is all that can tell the user when the app was closed (AD-352).
    static let lifetime: TimeInterval = 90
    private static let renewal: Duration = .seconds(30)

    static let shared = LiveActivityController()

    private let system: any LiveActivitySystem
    private let now: () -> Date
    private var activityID: String?
    private var dictation: Content?
    private var recording: Content?
    private var shown: Content?
    private var renewing: Task<Void, Never>?

    /// Tests pass a system that only remembers what it was asked to show.
    init(system: any LiveActivitySystem = SystemActivities.shared, now: @escaping () -> Date = Date.init) {
        self.system = system
        self.now = now
    }

    /// `inApp`: the dictation was started in Glyvox, so its text goes to no other app's field.
    func show(_ state: KeyboardBridge.State, inApp: Bool) {
        dictation = Self.content(for: state, inApp: inApp, at: now())
        show(recording ?? dictation)
    }

    /// A long recording on the Transcribe page; nil when it ended, however it ended.
    func showRecording(since started: Date?) {
        recording = started.map { Content(phase: .recording, recordingStartedAt: $0, source: .transcribe) }
        show(recording ?? dictation)
    }

    private func show(_ content: Content?) {
        guard content != shown else { return }
        shown = content
        guard let content else {
            renewing?.cancel()
            renewing = nil
            if let activityID { system.end(activityID) }
            activityID = nil
            return
        }
        if let activityID {
            system.update(activityID, content, staleDate: staleDate(of: content))
        } else {
            activityID = system.request(content, staleDate: staleDate(of: content))
        }
        guard renewing == nil else { return }
        // Glyvox runs for as long as the microphone is open, also in the background.
        renewing = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.renewal)
                guard !Task.isCancelled else { return }
                self?.renew()
            }
        }
    }

    /// Says that Glyvox is still running and what it shows is still true.
    func renew() {
        guard let activityID, let shown else { return }
        system.update(activityID, shown, staleDate: staleDate(of: shown))
    }

    private func staleDate(of content: Content) -> Date {
        let renewed = now().addingTimeInterval(Self.lifetime)
        // A session that waits is over at its end; one that records is extended instead.
        guard content.phase == .ready, let ends = content.endsAt else { return renewed }
        return min(ends, renewed)
    }

    /// What the activity shows for a state; nil ends it. iOS counts the seconds down by
    /// itself, so the countdown needs only one update, when it starts.
    static func content(for state: KeyboardBridge.State, inApp: Bool = false, at now: Date) -> Content? {
        let source: Content.Source? = inApp ? .app : nil
        switch state.phase {
        case .off: return nil
        case .ready: return .init(phase: .ready, endsAt: state.endsAt, recordingStartedAt: nil, keepsRecording: state.keepsRecording)
        case .recording:
            var stopsAt: Date?
            if let started = state.recordingStartedAt, let countdown = RecordingLimitCountdown(limit: state.recordingLimit),
               countdown.reading(after: now.timeIntervalSince(started)) != nil {
                stopsAt = started.addingTimeInterval(countdown.limit)
            }
            return .init(phase: .recording, endsAt: state.endsAt, recordingStartedAt: state.recordingStartedAt, stopsAt: stopsAt, source: source)
        case .processing: return .init(phase: .processing, endsAt: state.endsAt, recordingStartedAt: nil, source: source)
        }
    }
}

/// Where Live Activities are shown.
@MainActor
protocol LiveActivitySystem: AnyObject {
    /// The new activity's identifier, or nil when iOS or the user does not allow one.
    func request(_ content: DictationActivityAttributes.ContentState, staleDate: Date) -> String?
    func update(_ id: String, _ content: DictationActivityAttributes.ContentState, staleDate: Date)
    func end(_ id: String)
}

/// ActivityKit. Activities are not Sendable, so only identifiers are kept and each task looks its
/// activity up again.
@MainActor
final class SystemActivities: LiveActivitySystem {
    static let shared = SystemActivities()

    /// Activities of this process. Any other is left from one that had no time to end it.
    private var own: Set<String> = []
    /// Requests to iOS go out one after another: an update that overtook a later one would stay.
    private var last: Task<Void, Never>?

    private init() {
        enqueue { [weak self] in
            for activity in Activity<DictationActivityAttributes>.activities {
                guard await self?.isOwn(activity.id) == false else { continue }
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        // iOS waits a moment for this when the user closes an app that still runs. When it does
        // not, the activity goes out of date by itself.
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            let done = DispatchSemaphore(value: 0)
            Task.detached(priority: .userInitiated) {
                for activity in Activity<DictationActivityAttributes>.activities {
                    await activity.end(nil, dismissalPolicy: .immediate)
                }
                done.signal()
            }
            _ = done.wait(timeout: .now() + 1)
        }
    }

    func request(_ content: DictationActivityAttributes.ContentState, staleDate: Date) -> String? {
        guard ActivityAuthorizationInfo().areActivitiesEnabled,
              let id = try? Activity.request(attributes: DictationActivityAttributes(),
                                             content: ActivityContent(state: content, staleDate: staleDate)).id else { return nil }
        own.insert(id)
        return id
    }

    func update(_ id: String, _ content: DictationActivityAttributes.ContentState, staleDate: Date) {
        enqueue {
            for activity in Activity<DictationActivityAttributes>.activities where activity.id == id {
                await activity.update(ActivityContent(state: content, staleDate: staleDate))
            }
        }
    }

    func end(_ id: String) {
        enqueue {
            for activity in Activity<DictationActivityAttributes>.activities where activity.id == id {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    private func isOwn(_ id: String) -> Bool { own.contains(id) }

    private func enqueue(_ work: @escaping @Sendable () async -> Void) {
        last = Task.detached { [last] in
            await last?.value
            await work()
        }
    }
}
