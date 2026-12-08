import XCTest

final class HomebrewCacheTests: XCTestCase {

    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appending(path: "HomebrewCacheTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private var cache: URL { home.appending(path: "Library/Caches/Homebrew") }

    private func make(_ path: String) throws {
        let url = home.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
    }

    private func paths(_ urls: [URL]) -> [String] {
        // Listings can return /private/var/... for a /var/... home, so match
        // on the unique folder name rather than the full prefix.
        urls.map { $0.path.components(separatedBy: home.lastPathComponent).last ?? $0.path }
    }

    /// The layout `brew install` leaves behind: hashed downloads, a short
    /// name symlinked to each one, the API files and Homebrew's own caches.
    private func makeHomebrewCache() throws {
        try make("Library/Caches/Homebrew/downloads/40ed--ca-certificates--2026-12-03.all.bottle.tar.gz")
        try make("Library/Caches/Homebrew/api/formula.jws.json")
        try make("Library/Caches/Homebrew/bootsnap/compile-cache/00/abc")
        try make("Library/Caches/Homebrew/linkage.json")
        try make("Library/Caches/Homebrew/.cleaned")
        try FileManager.default.createSymbolicLink(
            at: cache.appending(path: "ca-certificates--2026-12-03"),
            withDestinationURL: URL(fileURLWithPath: "downloads/40ed--ca-certificates--2026-12-03.all.bottle.tar.gz")
        )
    }

    func test_default_cache_is_found() throws {
        try makeHomebrewCache()

        let existing = CleanCategory.homebrewCacheRoots(home: home).filter {
            FileManager.default.fileExists(atPath: $0.path)
        }
        XCTAssertEqual(paths(existing), ["/Library/Caches/Homebrew"])
    }

    func test_cleaning_takes_the_cache_contents_and_keeps_the_folder() throws {
        try makeHomebrewCache()

        let children = Cleaner.enumerableChildren(of: CleanCategory.homebrewCacheRoots(home: home))

        XCTAssertEqual(Set(paths(children)), [
            "/Library/Caches/Homebrew/downloads",
            "/Library/Caches/Homebrew/api",
            "/Library/Caches/Homebrew/bootsnap",
            "/Library/Caches/Homebrew/linkage.json",
            "/Library/Caches/Homebrew/ca-certificates--2026-12-03"
        ])
        XCTAssertFalse(children.contains { $0.standardizedFileURL.path == cache.standardizedFileURL.path })
    }

    func test_no_homebrew_cache_means_nothing_to_clean() {
        XCTAssertTrue(Cleaner.enumerableChildren(of: CleanCategory.homebrewCacheRoots(home: home)).isEmpty)
    }

    /// The row lives inside User Caches, so unchecking it while User Caches
    /// is cleaned must leave the Homebrew folder in place.
    func test_unchecked_homebrew_cache_survives_a_user_caches_clean() throws {
        try makeHomebrewCache()
        try make("Library/Caches/com.example.app/Cache.db")
        let userCaches = home.appending(path: "Library/Caches")

        let children = Cleaner.enumerableChildren(
            of: [userCaches],
            keeping: CleanCategory.homebrewCacheRoots(home: home)
        )

        XCTAssertEqual(paths(children), ["/Library/Caches/com.example.app"])
    }

    func test_built_in_homebrew_path_sits_inside_user_caches() {
        let homebrew = CleanCategory.homebrewCache.pathProvider().map { $0.standardizedFileURL.pathComponents }
        let caches = CleanCategory.userCaches.pathProvider().map { $0.standardizedFileURL.pathComponents }

        XCTAssertEqual(homebrew.count, 1)
        XCTAssertTrue(Cleaner.isStrictlyInside(homebrew[0], caches[0]))
    }

    func test_homebrew_cache_is_a_trash_based_developer_item() {
        XCTAssertTrue(CleanCategory.all.contains(CleanCategory.homebrewCache))
        XCTAssertEqual(CleanCategory.homebrewCache.section, .developer)
        XCTAssertNil(CleanCategory.homebrewCache.customClean)
        XCTAssertFalse(CleanCategory.homebrewCache.recyclesRootsDirectly)
    }
}
