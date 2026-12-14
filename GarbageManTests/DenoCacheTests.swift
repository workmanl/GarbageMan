import AppKit
import XCTest

final class DenoCacheTests: XCTestCase {

    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appending(path: "DenoCacheTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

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

    private let deno = "/Library/Caches/deno"

    /// The layout Deno 2.9 leaves in `DENO_DIR` after running a script with
    /// jsr:, npm: and https: imports, `localStorage`, the Cache API and
    /// `Deno.openKv()`, then `deno check`, `deno lint` and `deno fmt`.
    private func makeDenoDir() throws {
        let d = "Library/Caches/deno"
        try make("\(d)/remote/https/deno.land/0a1b2c")
        try make("\(d)/npm/registry.npmjs.org/chalk/5.6.2/package.json")
        try make("\(d)/gen/file/Users/me/proj/main.ts.js")
        try make("\(d)/registries/jsr.io_meta.json")
        try make("\(d)/v8_code_cache_v2")
        try make("\(d)/v8_code_cache_v2-wal")
        try make("\(d)/check_cache_v2")
        try make("\(d)/dep_analysis_cache_v2")
        try make("\(d)/location_data/100680ad/local_storage")
        try make("\(d)/location_data/100680ad/kv.sqlite3")
        try make("\(d)/location_data/web_cache/100680ad")
    }

    func test_every_cache_item_except_location_data_is_found() throws {
        try makeDenoDir()

        let items = CleanCategory.denoCacheItems(home: home)

        XCTAssertEqual(paths(items), [
            "\(deno)/check_cache_v2",
            "\(deno)/dep_analysis_cache_v2",
            "\(deno)/gen",
            "\(deno)/npm",
            "\(deno)/registries",
            "\(deno)/remote",
            "\(deno)/v8_code_cache_v2",
            "\(deno)/v8_code_cache_v2-wal"
        ])
    }

    /// `location_data` holds scripts' `localStorage`, Cache API data and
    /// default Deno KV databases (`kv.sqlite3`), so neither it, anything in
    /// it, nor the deno folder itself may be cleaned.
    func test_origin_storage_and_kv_databases_are_never_cleaned() throws {
        try makeDenoDir()

        let touched = paths(CleanCategory.denoCacheItems(home: home))

        for kept in [deno, "\(deno)/location_data", "\(deno)/location_data/100680ad/kv.sqlite3"] {
            XCTAssertFalse(touched.contains(kept), "\(kept) must not be cleaned")
        }
        XCTAssertFalse(touched.contains { $0.hasPrefix("\(deno)/location_data") })
    }

    func test_hidden_files_are_skipped_as_everywhere_in_quick_clean() throws {
        try makeDenoDir()
        try make("Library/Caches/deno/.DS_Store")

        XCTAssertFalse(paths(CleanCategory.denoCacheItems(home: home)).contains("\(deno)/.DS_Store"))
    }

    func test_only_origin_storage_means_nothing_to_clean() throws {
        try make("Library/Caches/deno/location_data/100680ad/local_storage")

        XCTAssertTrue(CleanCategory.denoCacheItems(home: home).isEmpty)
    }

    func test_no_deno_folder_means_nothing_to_clean() {
        XCTAssertTrue(CleanCategory.denoCacheItems(home: home).isEmpty)
    }

    /// Unchecking Deno Cache and cleaning User Caches keeps Deno's cache;
    /// only what the row leaves out goes with User Caches.
    func test_unchecked_deno_row_is_kept_when_user_caches_is_cleaned() throws {
        try makeDenoDir()

        let caches = home.appending(path: "Library/Caches")
        let kept = CleanCategory.denoCacheItems(home: home)
        let recycled = paths(Cleaner.enumerableChildren(of: [caches], keeping: kept))

        XCTAssertEqual(recycled, ["\(deno)/location_data"])
    }

    func test_built_in_items_are_strictly_inside_the_deno_cache_folder() {
        let denoDir = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Caches/deno").standardizedFileURL.pathComponents
        for url in CleanCategory.denoCache.pathProvider() {
            let components = url.standardizedFileURL.pathComponents
            XCTAssertEqual(Array(components.prefix(denoDir.count)), denoDir)
            XCTAssertEqual(components.count, denoDir.count + 1, "only direct items, never the folder itself")
            XCTAssertNotEqual(url.lastPathComponent, "location_data")
        }
    }

    func test_deno_cache_is_a_checked_trash_based_developer_item_that_moves_each_item_whole() {
        let row = CleanCategory.denoCache
        XCTAssertTrue(CleanCategory.all.contains(row))
        XCTAssertEqual(row.section, .developer)
        XCTAssertNil(row.customClean)
        XCTAssertTrue(row.recyclesRootsDirectly)
        XCTAssertTrue(row.selectedByDefault)
        XCTAssertNotNil(NSImage(systemSymbolName: row.symbol, accessibilityDescription: nil))
    }
}
