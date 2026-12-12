import Foundation

/// Go's module cache: every downloaded module, unpacked, plus the download
/// cache Go fetched it from.
///
/// Go makes most files and folders in the module cache read-only so nothing
/// edits a module after it has been verified, which makes a plain delete or
/// move to the Trash fail. Go's module reference says `go clean -modcache` is
/// usually the best way to remove it, so this category is sized from the
/// folder and cleaned with that command, the same way the uv cache is.
/// Go downloads the modules a build needs again.
enum GoModCacheCleaner {

    /// The default module cache, `$GOPATH/pkg/mod`, where GOPATH defaults to
    /// `~/go`. Never `~/go` itself: it also holds the tools installed with
    /// `go install` (`bin`) and any code kept there. Custom `GOPATH` and
    /// `GOMODCACHE` locations are not followed.
    static func cacheRoots(home: URL) -> [URL] {
        [home.appending(path: "go/pkg/mod")]
    }

    /// Where Go is usually installed. Apps opened from Finder don't get the
    /// shell's PATH, so the standard locations are checked directly: the
    /// official installer (`/usr/local/go`) and Homebrew on Apple silicon and
    /// Intel.
    static func executableCandidates() -> [URL] {
        [
            URL(fileURLWithPath: "/usr/local/go/bin/go"),
            URL(fileURLWithPath: "/opt/homebrew/bin/go"),
            URL(fileURLWithPath: "/usr/local/bin/go")
        ]
    }

    /// `go clean -modcache` for exactly `cacheRoot`, run through `env`.
    /// `GOMODCACHE` points Go at the folder this row sized, even when
    /// `go env -w` set another one. `GOTOOLCHAIN=local` stops Go from
    /// downloading a newer toolchain (into the module cache) first.
    static func cleanCommand(go: URL, cacheRoot: URL) -> (executable: URL, arguments: [String]) {
        (
            URL(fileURLWithPath: "/usr/bin/env"),
            ["GOMODCACHE=\(cacheRoot.path)", "GOTOOLCHAIN=local", go.path, "clean", "-modcache"]
        )
    }

    /// Run `go clean -modcache` on the default module cache. Not recoverable
    /// from the Trash.
    static func clean() async -> CustomCleanOutcome {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return await Task.detached(priority: .userInitiated) {
            await clean(cacheRoots: cacheRoots(home: home)) { root in
                guard let go = UvCacheCleaner.findExecutable(in: executableCandidates()) else {
                    return .notInstalled
                }
                let command = cleanCommand(go: go, cacheRoot: root)
                return UvCacheCleaner.run(command.executable, command.arguments, timeout: 300)
            }
        }.value
    }

    /// Core of `clean()`, with the Go call injected. Each existing folder is
    /// sized before and after, and reclaimed bytes are the difference, so a
    /// clean that fails or stops partway only counts what left the disk.
    static func clean(
        cacheRoots: [URL],
        runClean: (URL) -> UvCacheCleaner.RunResult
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
                message = "go clean -modcache exited with status \(status)."
            case .notInstalled:
                outcome.failed += 1
                message = "Go was not found in /usr/local/go/bin, /opt/homebrew/bin or /usr/local/bin."
            case .timedOut:
                outcome.failed += 1
                message = "go clean -modcache did not finish within 5 minutes."
            }
            if outcome.errorMessage == nil { outcome.errorMessage = message }
        }
        return outcome
    }
}
