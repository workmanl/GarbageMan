import XCTest

final class UvCacheCleanerTests: XCTestCase {

    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appending(path: "UvCacheCleanerTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private func write(_ path: String, bytes: Int) throws {
        let url = home.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: url)
    }

    private var cache: URL { home.appending(path: ".cache/uv") }

    private func makeCache() throws {
        try write(".cache/uv/CACHEDIR.TAG", bytes: 43)
        try write(".cache/uv/wheels-v6/pypi/requests/requests-2.32.3-py3-none-any.whl", bytes: 64 * 1024)
        try write(".cache/uv/sdists-v9/pypi/numpy/numpy-2.1.0.tar.gz", bytes: 256 * 1024)
    }

    // MARK: - Paths

    func test_cache_root_is_dot_cache_uv() {
        XCTAssertEqual(UvCacheCleaner.cacheRoots(home: home).map(\.lastPathComponent), ["uv"])
        XCTAssertEqual(UvCacheCleaner.cacheRoots(home: home).first?.deletingLastPathComponent().lastPathComponent, ".cache")
    }

    func test_finds_the_first_installed_uv() throws {
        let candidates = UvCacheCleaner.executableCandidates(home: home)
        XCTAssertNil(UvCacheCleaner.findExecutable(in: Array(candidates.prefix(2))))

        try write(".cargo/bin/uv", bytes: 8)
        let uv = candidates[1]
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: uv.path)
        XCTAssertEqual(UvCacheCleaner.findExecutable(in: Array(candidates.prefix(2))), uv)
    }

    func test_category_is_a_developer_item_cleaned_by_uv() {
        XCTAssertEqual(CleanCategory.uvCache.section, .developer)
        XCTAssertNotNil(CleanCategory.uvCache.customClean)
        XCTAssertFalse(CleanCategory.uvCache.recyclesRootsDirectly)
    }

    // MARK: - Clean outcome

    func test_successful_clean_counts_the_bytes_that_left_the_disk() async throws {
        try makeCache()
        let before = await CacheScanner.size(of: cache)
        var cleaned: [URL] = []

        let outcome = await UvCacheCleaner.clean(cacheRoots: [cache]) { root in
            cleaned.append(root)
            try? FileManager.default.removeItem(at: root)
            return .exited(0)
        }

        XCTAssertEqual(cleaned, [cache])
        XCTAssertEqual(outcome.succeeded, 1)
        XCTAssertEqual(outcome.failed, 0)
        XCTAssertNil(outcome.errorMessage)
        XCTAssertGreaterThan(before, 0)
        XCTAssertEqual(outcome.bytesReclaimed, before)
    }

    func test_partial_clean_counts_only_what_was_removed() async throws {
        try makeCache()
        let sdist = cache.appending(path: "sdists-v9")
        let sdistBytes = await CacheScanner.size(of: sdist)

        let outcome = await UvCacheCleaner.clean(cacheRoots: [cache]) { _ in
            try? FileManager.default.removeItem(at: sdist)
            return .exited(2)
        }

        XCTAssertEqual(outcome.succeeded, 0)
        XCTAssertEqual(outcome.failed, 1)
        XCTAssertEqual(outcome.bytesReclaimed, sdistBytes)
        XCTAssertEqual(outcome.errorMessage, "uv cache clean exited with status 2.")
    }

    func test_missing_uv_reports_an_error_and_reclaims_nothing() async throws {
        try makeCache()

        let outcome = await UvCacheCleaner.clean(cacheRoots: [cache]) { _ in .notInstalled }

        XCTAssertEqual(outcome.failed, 1)
        XCTAssertEqual(outcome.bytesReclaimed, 0)
        XCTAssertTrue(outcome.errorMessage?.contains("uv was not found") == true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cache.path))
    }

    func test_timeout_is_reported() async throws {
        try makeCache()

        let outcome = await UvCacheCleaner.clean(cacheRoots: [cache]) { _ in .timedOut }

        XCTAssertEqual(outcome.failed, 1)
        XCTAssertTrue(outcome.errorMessage?.contains("did not finish") == true)
    }

    func test_no_cache_folder_means_uv_is_not_run() async {
        var ran = false

        let outcome = await UvCacheCleaner.clean(cacheRoots: [cache]) { _ in
            ran = true
            return .exited(0)
        }

        XCTAssertFalse(ran)
        XCTAssertEqual(outcome, CustomCleanOutcome(succeeded: 0, failed: 0, errorMessage: nil))
    }

    /// Runs the real `uv cache clean --cache-dir` on a throwaway cache, when
    /// uv is installed, to check the arguments uv actually accepts.
    func test_real_uv_cleans_a_throwaway_cache() async throws {
        let realHome = FileManager.default.homeDirectoryForCurrentUser
        guard let uv = UvCacheCleaner.findExecutable(in: UvCacheCleaner.executableCandidates(home: realHome)) else {
            throw XCTSkip("uv is not installed")
        }
        try makeCache()

        let outcome = await UvCacheCleaner.clean(cacheRoots: [cache]) { root in
            UvCacheCleaner.run(uv, ["cache", "clean", "--cache-dir", root.path], timeout: 60)
        }

        XCTAssertEqual(outcome.succeeded, 1, outcome.errorMessage ?? "")
        XCTAssertGreaterThan(outcome.bytesReclaimed, 300 * 1024)
        let leftover = await CacheScanner.size(of: cache)
        XCTAssertEqual(leftover, 0)
    }

    // MARK: - Confirmation wording

    @MainActor
    func test_confirmation_names_categories_that_skip_the_trash() {
        let model = QuickCleanModel(categories: [
            CleanCategory.npmCache,
            CleanCategory.unavailableSimulators,
            CleanCategory.uvCache
        ])

        let note = QuickCleanModel.permanentDeleteNote(for: model.rows)
        XCTAssertTrue(note?.contains("Unavailable Simulators") == true)
        XCTAssertTrue(note?.contains("uv Cache") == true)
        XCTAssertTrue(note?.contains("can't be restored") == true)
        XCTAssertFalse(note?.contains("npm") == true)
    }

    @MainActor
    func test_no_note_when_everything_goes_to_the_trash() {
        let model = QuickCleanModel(categories: [CleanCategory.npmCache, CleanCategory.pipCache])
        XCTAssertNil(QuickCleanModel.permanentDeleteNote(for: model.rows))
    }
}
