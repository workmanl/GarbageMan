import XCTest

final class SwiftPMCacheTests: XCTestCase {

    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appending(path: "SwiftPMCacheTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private var cache: URL { home.appending(path: "Library/Caches/org.swift.swiftpm") }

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

    /// The layout `swift package resolve` leaves behind (a bare clone per
    /// dependency and the manifest database), plus a registry download,
    /// a binary-target artifact and the package collections index.
    private func makeSwiftPMCache() throws {
        try make("Library/Caches/org.swift.swiftpm/repositories/swift-argument-parser-54a11a8d/HEAD")
        try make("Library/Caches/org.swift.swiftpm/repositories/swift-argument-parser-54a11a8d/objects/pack/pack-1.pack")
        try make("Library/Caches/org.swift.swiftpm/manifests/manifest.db")
        try make("Library/Caches/org.swift.swiftpm/manifests/manifest.db-wal")
        try make("Library/Caches/org.swift.swiftpm/registry/downloads/example/package/1.0.0.zip")
        try make("Library/Caches/org.swift.swiftpm/artifacts/https___example_com_Lib_xcframework_zip/Lib.xcframework/Info.plist")
        try make("Library/Caches/org.swift.swiftpm/package-collection.db")
    }

    func test_default_cache_folders_are_found() throws {
        try makeSwiftPMCache()

        let existing = CleanCategory.swiftPMCacheRoots(home: home).filter {
            FileManager.default.fileExists(atPath: $0.path)
        }
        XCTAssertEqual(paths(existing), [
            "/Library/Caches/org.swift.swiftpm/repositories",
            "/Library/Caches/org.swift.swiftpm/manifests",
            "/Library/Caches/org.swift.swiftpm/registry/downloads"
        ])
    }

    /// Only what `swift package purge-cache` empties: the clones, the
    /// manifest cache and registry downloads. The folders themselves stay.
    func test_cleaning_takes_what_purge_cache_takes() throws {
        try makeSwiftPMCache()

        let children = Cleaner.enumerableChildren(of: CleanCategory.swiftPMCacheRoots(home: home))

        XCTAssertEqual(Set(paths(children)), [
            "/Library/Caches/org.swift.swiftpm/repositories/swift-argument-parser-54a11a8d",
            "/Library/Caches/org.swift.swiftpm/manifests/manifest.db",
            "/Library/Caches/org.swift.swiftpm/manifests/manifest.db-wal",
            "/Library/Caches/org.swift.swiftpm/registry/downloads/example"
        ])
    }

    func test_binary_artifacts_and_collections_index_are_not_cleaned() throws {
        try makeSwiftPMCache()

        let children = paths(Cleaner.enumerableChildren(of: CleanCategory.swiftPMCacheRoots(home: home)))

        XCTAssertFalse(children.contains { $0.contains("/artifacts") })
        XCTAssertFalse(children.contains { $0.hasSuffix("package-collection.db") })
        XCTAssertFalse(children.contains { $0 == "/Library/Caches/org.swift.swiftpm" })
    }

    func test_configuration_outside_caches_is_never_a_root() {
        let roots = CleanCategory.swiftPMCacheRoots(home: home).map(\.path)
        let config = home.appending(path: "Library/org.swift.swiftpm").path

        XCTAssertFalse(roots.contains { $0 == config || $0.hasPrefix(config + "/") })
    }

    func test_no_swiftpm_cache_means_nothing_to_clean() {
        XCTAssertTrue(Cleaner.enumerableChildren(of: CleanCategory.swiftPMCacheRoots(home: home)).isEmpty)
    }

    /// The row lives inside User Caches, so unchecking it while User Caches
    /// is cleaned must leave the package cache in place.
    func test_unchecked_swiftpm_cache_survives_a_user_caches_clean() throws {
        try makeSwiftPMCache()
        try make("Library/Caches/com.example.app/Cache.db")
        let userCaches = home.appending(path: "Library/Caches")

        let children = Cleaner.enumerableChildren(
            of: [userCaches],
            keeping: CleanCategory.swiftPMCacheRoots(home: home)
        )

        // The rest of the SwiftPM folder is still cleaned with User Caches,
        // as it was before this row existed.
        XCTAssertEqual(Set(paths(children)), [
            "/Library/Caches/com.example.app",
            "/Library/Caches/org.swift.swiftpm/artifacts",
            "/Library/Caches/org.swift.swiftpm/package-collection.db"
        ])
    }

    func test_built_in_swiftpm_paths_sit_inside_user_caches() {
        let swiftpm = CleanCategory.swiftPMCache.pathProvider().map { $0.standardizedFileURL.pathComponents }
        let caches = CleanCategory.userCaches.pathProvider().map { $0.standardizedFileURL.pathComponents }

        XCTAssertEqual(swiftpm.count, 3)
        for path in swiftpm {
            XCTAssertTrue(Cleaner.isStrictlyInside(path, caches[0]))
        }
    }

    func test_swiftpm_cache_is_a_trash_based_developer_item() {
        XCTAssertTrue(CleanCategory.all.contains(CleanCategory.swiftPMCache))
        XCTAssertEqual(CleanCategory.swiftPMCache.section, .developer)
        XCTAssertNil(CleanCategory.swiftPMCache.customClean)
        XCTAssertFalse(CleanCategory.swiftPMCache.recyclesRootsDirectly)
        XCTAssertTrue(CleanCategory.swiftPMCache.selectedByDefault)
    }
}
