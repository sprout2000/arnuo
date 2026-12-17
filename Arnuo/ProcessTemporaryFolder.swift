import Darwin
import Foundation

/// A folder of the temporary folder kept by this process only: `$TMPDIR/<name>/<process ID>`.
///
/// Files Arnuo keeps aside while it runs (copies for sharing, copies of an edited original) are removed when they're
/// no longer needed, but quitting can leave some. Clearing the whole `$TMPDIR/<name>` at launch would also remove the
/// files of another Arnuo still running (e.g. the test suite or a Debug build started while editing an image whose disk
/// was ejected, which would lose the edits), as the app isn't sandboxed and every process of the user shares `$TMPDIR`.
/// So each process keeps its own folder, and only the folders of processes that are no longer running are removed
enum ProcessTemporaryFolder {
    /// This process's folder under `$TMPDIR/<name>` (not created here: it's made with the first file put in it).
    /// Removes the folders left by processes no longer running
    nonisolated static func make(named name: String) -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        removeLeftovers(in: root)
        return root.appendingPathComponent(String(getpid()), isDirectory: true)
    }

    /// Removes what's in root except the folders of processes still running (this one included). Anything not named
    /// by a process ID (e.g. left by an earlier version, which put files straight in root) is removed too
    /// (internal so tests can use it)
    /// - Parameter isRunning: Whether a process is running (tests pass their own)
    nonisolated static func removeLeftovers(in root: URL, isRunning: (pid_t) -> Bool = isRunning) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return }
        for name in names {
            if let pid = pid_t(name), pid > 0, pid == getpid() || isRunning(pid) { continue }
            try? FileManager.default.removeItem(at: root.appendingPathComponent(name))
        }
    }

    /// Whether a process with that ID is running. A process of another user (EPERM) counts as running.
    /// An ID reused by an unrelated process only keeps a folder until a later launch
    nonisolated static func isRunning(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }
}
