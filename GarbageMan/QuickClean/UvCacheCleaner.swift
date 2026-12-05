import Foundation

/// uv's package cache (Python wheels, source dists and cached environments).
///
/// uv's documentation says it is never safe to change the cache directly by
/// removing files or folders, so this category is sized from the folder but
/// cleaned with `uv cache clean`, the same way Unavailable Simulators goes
/// through simctl. Everything in it can be downloaded again; on macOS uv
/// clones files into virtual environments, so existing environments keep
/// working after the cache is cleared.
enum UvCacheCleaner {

    /// uv's default cache folder on macOS (`$HOME/.cache/uv`), used when
    /// neither `UV_CACHE_DIR` nor `XDG_CACHE_HOME` is set.
    static func cacheRoots(home: URL) -> [URL] {
        [home.appending(path: ".cache/uv")]
    }

    /// Where uv is usually installed. Apps opened from Finder don't get the
    /// shell's PATH, so the standard install locations are checked directly:
    /// the official installer (`~/.local/bin`, `~/.cargo/bin` for older
    /// versions) and Homebrew on Apple silicon and Intel.
    static func executableCandidates(home: URL) -> [URL] {
        [
            home.appending(path: ".local/bin/uv"),
            home.appending(path: ".cargo/bin/uv"),
            URL(fileURLWithPath: "/opt/homebrew/bin/uv"),
            URL(fileURLWithPath: "/usr/local/bin/uv")
        ]
    }

    static func findExecutable(in candidates: [URL]) -> URL? {
        candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    enum RunResult: Equatable {
        case exited(Int32)
        case notInstalled
        case timedOut
    }

    /// Run `uv cache clean` on the default cache folder. Not recoverable from
    /// the Trash.
    static func clean() async -> CustomCleanOutcome {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return await Task.detached(priority: .userInitiated) {
            await clean(cacheRoots: cacheRoots(home: home)) { root in
                guard let uv = findExecutable(in: executableCandidates(home: home)) else {
                    return .notInstalled
                }
                return run(uv, ["cache", "clean", "--cache-dir", root.path], timeout: 120)
            }
        }.value
    }

    /// Core of `clean()`, with the uv call injected. `runClean` cleans one
    /// cache folder. Each existing folder is sized before and after, and
    /// reclaimed bytes are the difference, so a clean that fails or stops
    /// partway only counts what actually left the disk.
    static func clean(
        cacheRoots: [URL],
        runClean: (URL) -> RunResult
    ) async -> CustomCleanOutcome {
        let roots = cacheRoots.filter { FileManager.default.fileExists(atPath: $0.path) }
        var outcome = CustomCleanOutcome(succeeded: 0, failed: 0, errorMessage: nil)

        for root in roots {
            let before = await CacheScanner.size(of: root)
            let result = runClean(root)
            let after = FileManager.default.fileExists(atPath: root.path)
                ? await CacheScanner.size(of: root)
                : 0
            if before > after { outcome.bytesReclaimed &+= before - after }

            let message: String?
            switch result {
            case .exited(0):
                outcome.succeeded += 1
                message = nil
            case .exited(let status):
                outcome.failed += 1
                message = "uv cache clean exited with status \(status)."
            case .notInstalled:
                outcome.failed += 1
                message = "uv was not found in ~/.local/bin, ~/.cargo/bin, /opt/homebrew/bin or /usr/local/bin."
            case .timedOut:
                outcome.failed += 1
                message = "uv cache clean did not finish within 2 minutes. Another uv command may be using the cache."
            }
            if outcome.errorMessage == nil { outcome.errorMessage = message }
        }
        return outcome
    }

    /// Run a command with no input or output and a timeout.
    static func run(_ executable: URL, _ arguments: [String], timeout: TimeInterval) -> RunResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch { return .notInstalled }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            return .timedOut
        }
        return .exited(process.terminationStatus)
    }
}
