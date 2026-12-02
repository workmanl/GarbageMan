import XCTest

final class QuickCleanTotalsTests: XCTestCase {

    private typealias PathSize = QuickCleanModel.PathSize

    private func entry(_ path: String, _ bytes: UInt64) -> PathSize {
        PathSize(url: URL(fileURLWithPath: path), bytes: bytes)
    }

    func test_unrelated_paths_are_summed() {
        let total = QuickCleanModel.uniqueBytes(of: [
            entry("/Users/u/.npm", 100),
            entry("/Users/u/.gem", 50)
        ])
        XCTAssertEqual(total, 150)
    }

    func test_nested_path_is_counted_once() {
        let total = QuickCleanModel.uniqueBytes(of: [
            entry("/Users/u/Library/Caches/com.apple.Safari", 300),
            entry("/Users/u/Library/Caches", 1000)
        ])
        XCTAssertEqual(total, 1000)
    }

    func test_identical_paths_are_counted_once() {
        let total = QuickCleanModel.uniqueBytes(of: [
            entry("/Users/u/Library/Caches/pip", 40),
            entry("/Users/u/Library/Caches/pip/", 40)
        ])
        XCTAssertEqual(total, 40)
    }

    func test_sibling_with_shared_name_prefix_is_not_nested() {
        // "Caches-old" starts with the same characters as "Caches" but is a
        // different folder, so both count.
        let total = QuickCleanModel.uniqueBytes(of: [
            entry("/Users/u/Library/Caches", 10),
            entry("/Users/u/Library/Caches-old", 5)
        ])
        XCTAssertEqual(total, 15)
    }

    func test_empty_is_zero() {
        XCTAssertEqual(QuickCleanModel.uniqueBytes(of: []), 0)
    }

    // MARK: - Model integration

    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "GarbageManTotals-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    @MainActor
    func test_selected_total_does_not_double_count_nested_category() async throws {
        let caches = tmp.appending(path: "Caches")
        let browser = caches.appending(path: "Browser")
        let outside = tmp.appending(path: "AppSupportCache")
        try FileManager.default.createDirectory(at: browser, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data(count: 64 * 1024).write(to: caches.appending(path: "top.bin"))
        try Data(count: 128 * 1024).write(to: browser.appending(path: "b.bin"))
        try Data(count: 32 * 1024).write(to: outside.appending(path: "o.bin"))

        let parent = CleanCategory(id: "parent", title: "Parent", subtitle: "", symbol: "folder") { [caches] }
        // Like Chrome: one path inside the parent, one outside it.
        let child = CleanCategory(id: "child", title: "Child", subtitle: "", symbol: "folder") { [browser, outside] }

        let model = QuickCleanModel(categories: [parent, child])
        await model.scan()

        let parentSize = try XCTUnwrap(model.rows[0].size)
        let childSize = try XCTUnwrap(model.rows[1].size)
        let outsideSize = try XCTUnwrap(model.rows[1].pathSizes.first { $0.url == outside }?.bytes)

        // Row sizes are unchanged: each row still shows everything it covers.
        XCTAssertEqual(model.rows[1].pathSizes.reduce(0) { $0 + $1.bytes }, childSize)
        // Totals count the nested Browser folder once.
        XCTAssertEqual(model.totalSelectedBytes, parentSize + outsideSize)
        XCTAssertEqual(model.totalBytes, parentSize + outsideSize)
        XCTAssertEqual(model.cleanableBytes, parentSize + outsideSize)
        XCTAssertLessThan(model.totalSelectedBytes, parentSize + childSize)

        // Deselecting the parent: the child counts in full again.
        model.setSelection(for: "parent", to: false)
        XCTAssertEqual(model.totalSelectedBytes, childSize)
    }

    @MainActor
    func test_selected_total_leaves_out_deselected_nested_category() async throws {
        let caches = tmp.appending(path: "Caches")
        let browser = caches.appending(path: "Browser")
        try FileManager.default.createDirectory(at: browser, withIntermediateDirectories: true)
        try Data(count: 64 * 1024).write(to: caches.appending(path: "top.bin"))
        try Data(count: 128 * 1024).write(to: browser.appending(path: "b.bin"))

        let parent = CleanCategory(id: "parent", title: "Parent", subtitle: "", symbol: "folder") { [caches] }
        let child = CleanCategory(id: "child", title: "Child", subtitle: "", symbol: "folder") { [browser] }
        let model = QuickCleanModel(categories: [parent, child])
        await model.scan()

        let parentSize = try XCTUnwrap(model.rows[0].size)
        let childSize = try XCTUnwrap(model.rows[1].size)
        XCTAssertGreaterThan(childSize, 0)

        // The clean keeps a deselected nested folder, so the totals do too.
        model.setSelection(for: "child", to: false)
        XCTAssertEqual(model.totalSelectedBytes, parentSize - childSize)
        XCTAssertEqual(model.cleanableBytes, parentSize - childSize)
        // The parent row itself still shows everything it covers.
        XCTAssertEqual(model.rows[0].size, parentSize)
    }

    func test_kept_entry_outside_selection_is_not_subtracted() {
        let total = QuickCleanModel.uniqueBytes(
            of: [entry("/Users/u/Library/Caches/com.apple.Safari", 300)],
            keeping: [entry("/Users/u/Library/Caches", 1000), entry("/Users/u/.npm", 50)]
        )
        XCTAssertEqual(total, 300)
    }

    // MARK: - Reclaimed bytes after a clean

    func test_movedBytes_counts_only_items_that_moved() {
        let big = URL(fileURLWithPath: "/Users/u/Library/Caches/big")
        let small = URL(fileURLWithPath: "/Users/u/Library/Caches/small")
        let bytes = QuickCleanModel.movedBytes(
            succeeded: [small],
            sizes: [big: 5_000_000_000, small: 4_096]
        )
        // A count ratio would report half of 5 GB here.
        XCTAssertEqual(bytes, 4_096)
    }

    func test_movedBytes_matches_standardized_paths_once() {
        let a = URL(fileURLWithPath: "/Users/u/.npm/_cacache")
        let aAgain = URL(fileURLWithPath: "/Users/u/.npm/./_cacache")
        let bytes = QuickCleanModel.movedBytes(succeeded: [aAgain, a], sizes: [a: 700])
        XCTAssertEqual(bytes, 700)
    }

    func test_movedBytes_is_zero_when_nothing_moved() {
        let a = URL(fileURLWithPath: "/Users/u/Library/Logs/x")
        XCTAssertEqual(QuickCleanModel.movedBytes(succeeded: [], sizes: [a: 99]), 0)
    }

    @MainActor
    func test_custom_clean_reports_the_bytes_its_cleaner_measured() async throws {
        let devices = tmp.appending(path: "Devices")
        try FileManager.default.createDirectory(at: devices, withIntermediateDirectories: true)
        try Data(count: 1024 * 1024).write(to: devices.appending(path: "big.img"))

        // Like Unavailable Simulators: one of two items removed, and the
        // cleaner measured 4 KB actually gone.
        let category = CleanCategory(
            id: "sims", title: "Sims", subtitle: "", symbol: "iphone",
            customClean: { CustomCleanOutcome(succeeded: 1, failed: 1, bytesReclaimed: 4_096, errorMessage: nil) }
        ) { [devices] }
        let model = QuickCleanModel(categories: [category])
        await model.scan()
        XCTAssertGreaterThan(try XCTUnwrap(model.rows[0].size), 1_000_000)

        await model.clean()

        // The old count ratio reported half the row size (about 512 KB).
        XCTAssertEqual(model.lastCleanOutcome?.bytesReclaimedEstimate, 4_096)
        XCTAssertEqual(model.lastCleanOutcome?.recycled, 1)
        XCTAssertEqual(model.lastCleanOutcome?.failed, 1)
        XCTAssertEqual(model.rows[0].lastReclaimed, 4_096)
    }
}

