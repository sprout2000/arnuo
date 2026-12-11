import Foundation

/// Makes a timer that runs on the main thread's run loop (each caller adds it to the run loop).
/// The type of a Timer block doesn't say which thread calls it, so in Swift 6 it can't touch main actor
/// state. A timer added to the main run loop runs on the main thread, so the body is called after
/// stating that with MainActor.assumeIsolated
@MainActor
func makeMainTimer(interval: TimeInterval, repeats: Bool,
                   _ body: @escaping @MainActor (Timer) -> Void) -> Timer {
    // In Swift 6, a main actor function (body) can be carried into the Timer block (@Sendable) as is
    Timer(timeInterval: interval, repeats: repeats) { timer in
        nonisolated(unsafe) let timer = timer
        MainActor.assumeIsolated { body(timer) }
    }
}
