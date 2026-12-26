import Foundation

/// Lock waits for file work and security changes. Quit also waits for loading and lock itself.
/// Recheck after resumption because another operation can begin before this actor runs again.
@MainActor final class OperationBarrier {
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func begin() { active += 1 }
    func end() {
        precondition(active > 0)
        active -= 1
        if active == 0 { stateChanged() }
    }
    func stateChanged() {
        guard active == 0 else { return }
        let ready = waiters
        waiters.removeAll()
        for waiter in ready { waiter.resume() }
    }
    func wait(while busy: () -> Bool) async {
        while active > 0 || busy() {
            await withCheckedContinuation { waiters.append($0) }
        }
    }
}
