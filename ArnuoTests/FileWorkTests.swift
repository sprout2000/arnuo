import Foundation
import Testing
@testable import Arnuo

/// Work that reads files runs on GCD, so reads left waiting on a stalled file server don't hold up the rest
@Suite("File work")
struct FileWorkTests {
    @Test("Work still starts while more reads than the Mac has cores are left waiting at the same priority")
    func notHeldUpByWaitingReads() async throws {
        // Reads stuck on a file server that stopped answering (a wait that can't be called off)
        let release = DispatchSemaphore(value: 0)
        let stuck = ProcessInfo.processInfo.activeProcessorCount + 4
        for _ in 0..<stuck {
            Task.detached { await FileWork.run(qos: .utility) { _ = release.wait(timeout: .now() + 10) } }
        }
        defer { for _ in 0..<stuck { release.signal() } }
        try await Task.sleep(for: .milliseconds(300))

        // Another image's work at the same priority starts right away
        let start = Date()
        let started = await FileWork.run(qos: .utility) { Date() }
        #expect(started.timeIntervalSince(start) < 2)
    }

    @Test("Work isn't run if the caller is cancelled before it starts, and its result comes back otherwise")
    func cancelledBeforeStart() async {
        let task = Task<Int?, Never> {
            withUnsafeCurrentTask { $0?.cancel() }
            return await FileWork.runUnlessCancelled(qos: .utility) { 1 }
        }
        #expect(await task.value == nil)
        #expect(await FileWork.runUnlessCancelled(qos: .utility) { 2 } == 2)
    }

    @Test("Task priorities map to the matching quality of service")
    func priorityMapping() {
        #expect(FileWork.qos(for: .userInitiated) == .userInitiated)
        #expect(FileWork.qos(for: .medium) == .default)
        #expect(FileWork.qos(for: .utility) == .utility)
        #expect(FileWork.qos(for: .background) == .background)
    }
}
