import AppKit
import XCTest

final class BunCacheRootsTests: XCTestCase {

    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appending(path: "BunCacheRootsTests-\(UUID().uuidString)")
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
        CleanCategory.bunCacheRoots(home: home).filter {
            FileManager.default.fileExists(atPath: $0.path)
        }
    }

    /// A typical Bun install: the binary, a global package and the cache
    /// (package folders plus cached registry manifests).
    private func makeBunHome() throws {
        try make(".bun/bin/bun", file: true)
        try make(".bun/install/global/package.json", file: true)
        try make(".bun/install/global/node_modules/typescript/package.json", file: true)
        try make(".bun/install/cache/lodash@4.17.21@@@1/package.json", file: true)
        try make(".bun/install/cache/32a94fa33cc6c369.npm", file: true)
    }

    func test_default_cache_is_found() throws {
        try makeBunHome()

        XCTAssertEqual(paths(existingRoots()), ["/.bun/install/cache"])
    }

    func test_cleaning_takes_only_the_cache_contents() throws {
        try makeBunHome()

        let children = Cleaner.enumerableChildren(of: CleanCategory.bunCacheRoots(home: home))

        XCTAssertEqual(Set(paths(children)), [
            "/.bun/install/cache/lodash@4.17.21@@@1",
            "/.bun/install/cache/32a94fa33cc6c369.npm"
        ])
        XCTAssertFalse(children.contains { $0.path.contains("/.bun/bin") })
        XCTAssertFalse(children.contains { $0.path.contains("/install/global") })
    }

    func test_xdg_cache_home_layout_is_covered() throws {
        try make(".cache/.bun/install/cache/react@19.0.0@@@1/package.json", file: true)

        XCTAssertEqual(paths(existingRoots()), ["/.cache/.bun/install/cache"])
    }

    func test_no_bun_folders_means_nothing_to_clean() {
        XCTAssertTrue(existingRoots().isEmpty)
    }

    func test_bun_cache_is_a_trash_based_developer_item() {
        XCTAssertTrue(CleanCategory.all.contains(CleanCategory.bunCache))
        XCTAssertEqual(CleanCategory.bunCache.section, .developer)
        XCTAssertNil(CleanCategory.bunCache.customClean)
        XCTAssertFalse(CleanCategory.bunCache.recyclesRootsDirectly)
    }

    func test_every_category_symbol_exists() {
        for category in CleanCategory.all {
            XCTAssertNotNil(
                NSImage(systemSymbolName: category.symbol, accessibilityDescription: nil),
                "\(category.title) uses unknown SF Symbol \(category.symbol)"
            )
        }
    }
}
