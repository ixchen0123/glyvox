import AppKit

/// Whether someone can look at the screen. A message shown for five seconds while the Mac
/// sleeps, its displays are off or its session is locked is gone before anyone reads it,
/// so it waits here. The lock notifications are undocumented; without them a message only
/// shows earlier.
@MainActor
final class ScreenPresence {
    private enum Absence: Hashable { case asleep, displaysOff, locked, switchedOut }

    /// The Mac goes to sleep or shows another user. A dark display or the lock alone is neither.
    var onLeave: (@MainActor () -> Void)?
    var isAway: Bool { !absences.isEmpty || returning != nil }

    private var absences: Set<Absence> = []
    private var waiting: (@MainActor () -> Void)?
    private var returning: Task<Void, Never>?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private let settle: @MainActor () async throws -> Void

    init(workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
         session: NotificationCenter = DistributedNotificationCenter.default(),
         settle: @escaping @MainActor () async throws -> Void = { try await Task.sleep(for: .seconds(1)) }) {
        self.settle = settle
        observe(workspace, .asleep, from: NSWorkspace.willSleepNotification, to: NSWorkspace.didWakeNotification)
        observe(workspace, .displaysOff, from: NSWorkspace.screensDidSleepNotification, to: NSWorkspace.screensDidWakeNotification)
        observe(workspace, .switchedOut, from: NSWorkspace.sessionDidResignActiveNotification, to: NSWorkspace.sessionDidBecomeActiveNotification)
        observe(session, .locked, from: Notification.Name("com.apple.screenIsLocked"), to: Notification.Name("com.apple.screenIsUnlocked"))
    }

    isolated deinit {
        returning?.cancel()
        for (center, observer) in observers { center.removeObserver(observer) }
    }

    /// Runs `action` now, or once the person is back. Only the latest one waits.
    func whenPresent(_ action: @escaping @MainActor () -> Void) {
        guard isAway else { return action() }
        waiting = action
    }

    private func observe(_ center: NotificationCenter, _ absence: Absence, from start: Notification.Name, to end: Notification.Name) {
        for (name, begins) in [(start, true), (end, false)] {
            observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.note(absence, begins: begins) }
            }))
        }
    }

    private func note(_ absence: Absence, begins: Bool) {
        returning?.cancel()
        returning = nil
        if begins { absences.insert(absence) } else { absences.remove(absence) }
        if begins, absence == .asleep || absence == .switchedOut { onLeave?() }
        guard absences.isEmpty else { return }
        // The displays, the wake and the lock report separately, in no fixed order.
        returning = Task { [weak self, settle] in
            guard (try? await settle()) != nil, !Task.isCancelled, let self else { return }
            self.returning = nil
            let action = self.waiting
            self.waiting = nil
            action?()
        }
    }
}
