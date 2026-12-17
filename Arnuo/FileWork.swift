import Foundation

/// Runs work that reads files, which can wait a long time on a file server that stopped answering, on a GCD queue
/// rather than Swift's cooperative thread pool.
///
/// The cooperative pool has only as many threads as the Mac has cores for each priority, and a read that waits
/// can't be called off. A few thumbnails or images left waiting on a stalled server would take all of them, and
/// everything else at that priority (another folder's images and thumbnails, the bottom toolbar's file info, the
/// editor's thumbnails) wouldn't start until the server timed out. GCD adds threads when its threads wait.
enum FileWork {
    /// Runs the work on a GCD queue of the given quality of service and returns its result
    static func run<T: Sendable>(qos: DispatchQoS.QoSClass, _ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: qos).async { continuation.resume(returning: work()) }
        }
    }

    /// Runs the work on a GCD queue unless the calling task is cancelled before it starts (nil then).
    /// Work already running finishes (a read can't be stopped midway); the caller discards its result
    static func runUnlessCancelled<T: Sendable>(qos: DispatchQoS.QoSClass,
                                                _ work: @escaping @Sendable () -> T?) async -> T? {
        let cancelled = CancelFlag()
        return await withTaskCancellationHandler {
            await run(qos: qos) { cancelled.isSet ? nil : work() }
        } onCancel: {
            cancelled.set()
        }
    }

    /// The quality of service matching a task priority (for work moved from a detached task)
    static func qos(for priority: TaskPriority) -> DispatchQoS.QoSClass {
        switch priority {
        case .high, .userInitiated: .userInitiated
        case .medium: .default
        case .low, .utility: .utility
        case .background: .background
        default: priority > .medium ? .userInitiated : (priority > .utility ? .default : .utility)
        }
    }

    /// Whether a task was cancelled, read from the GCD thread that runs its work
    private final class CancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }
}
