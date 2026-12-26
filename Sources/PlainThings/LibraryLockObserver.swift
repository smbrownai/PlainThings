import AppKit

/// Tracks paired OS transitions so a wake cannot reopen buffers behind a still-locked
/// screen or an inactive user session. No global notifications are posted by tests.
@MainActor final class LibraryLockObserver {
    private enum Blocker: Hashable { case sleep, display, session, screen }
    private let workspace: NotificationCenter
    private let distributed: NotificationCenter
    private var workspaceTokens: [NSObjectProtocol] = []
    private var distributedTokens: [NSObjectProtocol] = []
    private var blockers: Set<Blocker> = []
    private let lock: @MainActor () async -> Void
    private let resume: @MainActor () async -> Void
    private var lockTask: Task<Void, Never>?
    private var resumeTask: Task<Void, Never>?
    private var resumeGeneration = UUID()

    init(workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
         distributed: NotificationCenter = DistributedNotificationCenter.default(),
         resume: @escaping @MainActor () async -> Void = {},
         lock: @escaping @MainActor () async -> Void) {
        self.workspace = workspace; self.distributed = distributed; self.lock = lock; self.resume = resume
        for (name, blocker, locked) in [
            (NSWorkspace.willSleepNotification, Blocker.sleep, true),
            (NSWorkspace.didWakeNotification, .sleep, false),
            (NSWorkspace.screensDidSleepNotification, .display, true),
            (NSWorkspace.screensDidWakeNotification, .display, false),
            (NSWorkspace.sessionDidResignActiveNotification, .session, true),
            (NSWorkspace.sessionDidBecomeActiveNotification, .session, false)
        ] {
            workspaceTokens.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.receive(blocker, locked: locked) }
            })
        }
        for (name, locked) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            distributedTokens.append(distributed.addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.receive(.screen, locked: locked) }
            })
        }
    }
    private func receive(_ blocker: Blocker, locked: Bool) {
        if locked {
            resumeTask?.cancel(); resumeTask = nil; resumeGeneration = UUID()
            blockers.insert(blocker)
            let previous = lockTask, lock = self.lock
            lockTask = Task { await previous?.value; await lock() }
        } else {
            blockers.remove(blocker)
            guard blockers.isEmpty, resumeTask == nil else { return }
            let pendingLock = lockTask, generation = resumeGeneration
            resumeTask = Task { [weak self] in
                await pendingLock?.value
                guard let self else { return }
                defer { if self.resumeGeneration == generation { self.resumeTask = nil } }
                guard !Task.isCancelled, self.blockers.isEmpty else { return }
                await self.resume()
            }
        }
    }
    func waitForTransitions() async { await lockTask?.value; await resumeTask?.value }
    isolated deinit {
        lockTask?.cancel(); resumeTask?.cancel()
        workspaceTokens.forEach { workspace.removeObserver($0) }
        distributedTokens.forEach { distributed.removeObserver($0) }
    }
}
