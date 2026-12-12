import XCTest

final class GoModCacheCleanerTests: XCTestCase {

    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appending(path: "GoModCacheCleanerTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        makeWritable(home)
        try? FileManager.default.removeItem(at: home)
    }

    private func write(_ path: String, bytes: Int) throws {
        let url = home.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: url)
    }

    private func setPermissions(_ path: String, _ mode: Int) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: home.appending(path: path).path)
    }

    private func makeWritable(_ root: URL) {
        let fm = FileManager.default
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        guard let walker = fm.enumerator(atPath: root.path) else { return }
        for case let relative as String in walker {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appending(path: relative).path)
        }
    }

    private var cache: URL { home.appending(path: "go/pkg/mod") }

    /// A module cache laid out like Go's: an unpacked module made read-only
    /// the way Go leaves it, and the download cache it came from. Next to it,
    /// a tool installed with `go install` and the checksum database cache,
    /// which are not part of the module cache.
    private func makeCache() throws {
        try write("go/pkg/mod/golang.org/x/text@v0.3.8/go.mod", bytes: 34)
        try write("go/pkg/mod/golang.org/x/text@v0.3.8/unicode/norm/tables.go", bytes: 128 * 1024)
        try write("go/pkg/mod/cache/download/golang.org/x/text/@v/v0.3.8.zip", bytes: 256 * 1024)
        try write("go/bin/gopls", bytes: 64)
        try write("go/pkg/sumdb/sum.golang.org/latest", bytes: 16)
        try setPermissions("go/pkg/mod/golang.org/x/text@v0.3.8/unicode/norm/tables.go", 0o444)
        try setPermissions("go/pkg/mod/golang.org/x/text@v0.3.8/go.mod", 0o444)
        try setPermissions("go/pkg/mod/golang.org/x/text@v0.3.8/unicode/norm", 0o555)
        try setPermissions("go/pkg/mod/golang.org/x/text@v0.3.8/unicode", 0o555)
        try setPermissions("go/pkg/mod/golang.org/x/text@v0.3.8", 0o555)
    }

    // MARK: - Paths and command

    func test_cache_root_is_go_pkg_mod_never_go_itself() {
        let roots = GoModCacheCleaner.cacheRoots(home: home)
        XCTAssertEqual(roots.map { $0.path.replacingOccurrences(of: home.path, with: "") }, ["/go/pkg/mod"])
    }

    func test_finds_the_first_installed_go() throws {
        let first = home.appending(path: "usr/local/go/bin/go")
        let second = home.appending(path: "opt/homebrew/bin/go")
        XCTAssertNil(UvCacheCleaner.findExecutable(in: [first, second]))

        try write("opt/homebrew/bin/go", bytes: 8)
        try setPermissions("opt/homebrew/bin/go", 0o755)
        XCTAssertEqual(UvCacheCleaner.findExecutable(in: [first, second]), second)
        XCTAssertEqual(GoModCacheCleaner.executableCandidates().first?.path, "/usr/local/go/bin/go")
    }

    func test_command_targets_the_sized_folder_and_never_downloads_a_toolchain() {
        let go = URL(fileURLWithPath: "/usr/local/go/bin/go")
        let command = GoModCacheCleaner.cleanCommand(go: go, cacheRoot: cache)

        XCTAssertEqual(command.executable.path, "/usr/bin/env")
        XCTAssertEqual(command.arguments, [
            "GOMODCACHE=\(cache.path)", "GOTOOLCHAIN=local", "/usr/local/go/bin/go", "clean", "-modcache"
        ])
    }

    func test_category_is_a_developer_item_cleaned_by_go() {
        XCTAssertEqual(CleanCategory.goModCache.section, .developer)
        XCTAssertNotNil(CleanCategory.goModCache.customClean)
        XCTAssertFalse(CleanCategory.goModCache.recyclesRootsDirectly)
        XCTAssertTrue(CleanCategory.goModCache.selectedByDefault)
    }

    // MARK: - Clean outcome

    func test_successful_clean_counts_the_bytes_that_left_the_disk() async throws {
        try makeCache()
        let before = await CacheScanner.size(of: cache)
        var cleaned: [URL] = []

        let outcome = await GoModCacheCleaner.clean(cacheRoots: [cache]) { root in
            cleaned.append(root)
            self.makeWritable(root)
            try? FileManager.default.removeItem(at: root)
            return .exited(0)
        }

        XCTAssertEqual(cleaned, [cache])
        XCTAssertEqual(outcome.succeeded, 1)
        XCTAssertEqual(outcome.failed, 0)
        XCTAssertNil(outcome.errorMessage)
        XCTAssertGreaterThan(before, 300 * 1024)
        XCTAssertEqual(outcome.bytesReclaimed, before)
    }

    func test_failed_clean_reports_the_status() async throws {
        try makeCache()

        let outcome = await GoModCacheCleaner.clean(cacheRoots: [cache]) { _ in .exited(1) }

        XCTAssertEqual(outcome.succeeded, 0)
        XCTAssertEqual(outcome.failed, 1)
        XCTAssertEqual(outcome.bytesReclaimed, 0)
        XCTAssertEqual(outcome.errorMessage, "go clean -modcache exited with status 1.")
    }

    func test_missing_go_reports_an_error_and_reclaims_nothing() async throws {
        try makeCache()

        let outcome = await GoModCacheCleaner.clean(cacheRoots: [cache]) { _ in .notInstalled }

        XCTAssertEqual(outcome.failed, 1)
        XCTAssertEqual(outcome.bytesReclaimed, 0)
        XCTAssertTrue(outcome.errorMessage?.contains("Go was not found") == true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cache.path))
    }

    func test_timeout_is_reported() async throws {
        try makeCache()

        let outcome = await GoModCacheCleaner.clean(cacheRoots: [cache]) { _ in .timedOut }

        XCTAssertEqual(outcome.failed, 1)
        XCTAssertTrue(outcome.errorMessage?.contains("did not finish") == true)
    }

    func test_no_cache_folder_means_go_is_not_run() async {
        var ran = false

        let outcome = await GoModCacheCleaner.clean(cacheRoots: [cache]) { _ in
            ran = true
            return .exited(0)
        }

        XCTAssertFalse(ran)
        XCTAssertEqual(outcome, CustomCleanOutcome(succeeded: 0, failed: 0, errorMessage: nil))
    }

    /// Runs the real `go clean -modcache` on a throwaway read-only cache,
    /// when Go is installed in a standard place (or `GARBAGEMAN_TEST_GO`
    /// names a go binary), to check the command Go actually accepts. Only the
    /// module cache may go: `go/bin` and `go/pkg/sumdb` stay.
    func test_real_go_cleans_a_throwaway_read_only_cache() async throws {
        let override = ProcessInfo.processInfo.environment["GARBAGEMAN_TEST_GO"].map { URL(fileURLWithPath: $0) }
        guard let go = UvCacheCleaner.findExecutable(in: (override.map { [$0] } ?? []) + GoModCacheCleaner.executableCandidates()) else {
            throw XCTSkip("Go is not installed")
        }
        try makeCache()
        let before = await CacheScanner.size(of: cache)

        let outcome = await GoModCacheCleaner.clean(cacheRoots: GoModCacheCleaner.cacheRoots(home: home)) { root in
            let command = GoModCacheCleaner.cleanCommand(go: go, cacheRoot: root)
            return UvCacheCleaner.run(command.executable, command.arguments, timeout: 60)
        }

        XCTAssertEqual(outcome.succeeded, 1, outcome.errorMessage ?? "")
        XCTAssertEqual(outcome.bytesReclaimed, before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appending(path: "go/bin/gopls").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appending(path: "go/pkg/sumdb/sum.golang.org/latest").path))
    }

    // MARK: - Confirmation wording

    @MainActor
    func test_confirmation_says_the_go_cache_skips_the_trash() {
        let model = QuickCleanModel(categories: [CleanCategory.npmCache, CleanCategory.goModCache])

        let note = QuickCleanModel.permanentDeleteNote(for: model.rows)
        XCTAssertEqual(note, "Go Module Cache is deleted with its own tool and can't be restored from the Trash.")
    }
}
