import XCTest

final class YarnCacheRootsTests: XCTestCase {

    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appending(path: "YarnCacheRootsTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private func make(_ path: String, file: Bool = false) throws {
        let url = home.appending(path: path)
        if file {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        } else {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    private func paths(_ urls: [URL]) -> [String] {
        // Listings can return /private/var/... for a /var/... home, so match
        // on the unique folder name rather than the full prefix.
        urls.map { $0.path.components(separatedBy: home.lastPathComponent).last ?? $0.path }
    }

    private func existingRoots() -> [URL] {
        CleanCategory.yarnCacheRoots(home: home).filter {
            FileManager.default.fileExists(atPath: $0.path)
        }
    }

    func test_yarn_berry_global_cache_is_found() throws {
        try make("Library/Caches/Yarn/v6")
        try make(".yarn/berry/cache/lodash-npm-4.17.21-6382451519-c08619c038.zip", file: true)

        XCTAssertEqual(paths(existingRoots()), [
            "/Library/Caches/Yarn",
            "/.yarn/berry/cache"
        ])
    }

    func test_cleaning_the_roots_leaves_the_rest_of_the_global_folder() throws {
        try make(".yarn/berry/cache/lodash-npm-4.17.21-6382451519-c08619c038.zip", file: true)
        try make(".yarn/berry/metadata/npm/lodash.json", file: true)

        let children = Cleaner.enumerableChildren(of: CleanCategory.yarnCacheRoots(home: home))

        XCTAssertEqual(paths(children), ["/.yarn/berry/cache/lodash-npm-4.17.21-6382451519-c08619c038.zip"])
    }

    func test_a_folder_named_yarn_cache_in_home_is_not_a_root() throws {
        try make(".yarn/cache/keep.zip", file: true)

        XCTAssertTrue(existingRoots().isEmpty)
    }

    func test_xdg_layout_is_covered() throws {
        try make(".local/share/yarn/berry/cache")

        XCTAssertEqual(paths(existingRoots()), ["/.local/share/yarn/berry/cache"])
    }

    func test_no_yarn_folders_means_nothing_to_clean() {
        XCTAssertTrue(existingRoots().isEmpty)
    }
}
