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

struct SyncTiming {
    var debounce: TimeInterval = 5
    var maximumWait: TimeInterval = 30
    var fallbackInterval: TimeInterval = 15 * 60
    var inactivity: TimeInterval = 30
}

enum SyncTrigger {
    case localDataChanged
    case manual
    case peerConnected(PeerEndpointID)
    case periodic(PeerEndpointID)
}

enum SyncReason: String {
    case localDataChanged, manual, peerConnected, periodic
}
