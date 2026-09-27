import Foundation

protocol ScheduledTask {
    func invalidate()
}

/// Call on the main queue; scheduled actions must also run on the main queue.
protocol SyncScheduler {
    func schedule(after delay: TimeInterval, action: @escaping () -> Void) -> ScheduledTask
}

struct RunLoopSyncScheduler: SyncScheduler {
    func schedule(after delay: TimeInterval, action: @escaping () -> Void) -> ScheduledTask {
        Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { _ in action() }
    }
}

extension Timer: ScheduledTask {}
