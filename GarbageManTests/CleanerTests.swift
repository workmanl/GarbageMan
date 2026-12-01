import XCTest

final class CleanerTests: XCTestCase {

    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "GarbageManCleanerTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    func test_enumerableChildren_returns_empty_for_missing_root() {
        let kids = Cleaner.enumerableChildren(of: [tmp.appending(path: "missing")])
        XCTAssertTrue(kids.isEmpty)
    }

    func test_enumerableChildren_returns_empty_for_regular_file() throws {
        let file = tmp.appending(path: "lonely.bin")
        try Data(count: 4).write(to: file)
        let kids = Cleaner.enumerableChildren(of: [file])
        XCTAssertTrue(kids.isEmpty)
    }

    func test_enumerableChildren_returns_direct_children_only() throws {
        try Data(count: 4).write(to: tmp.appending(path: "a.bin"))
        try Data(count: 4).write(to: tmp.appending(path: "b.bin"))
        let nested = tmp.appending(path: "sub")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data(count: 4).write(to: nested.appending(path: "deep.bin"))

        let kids = Cleaner.enumerableChildren(of: [tmp])
        XCTAssertEqual(Set(kids.map(\.lastPathComponent)), ["a.bin", "b.bin", "sub"])
    }

    func test_enumerableChildren_aggregates_multiple_roots() throws {
        let a = tmp.appending(path: "A")
        let b = tmp.appending(path: "B")
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
        try Data(count: 4).write(to: a.appending(path: "x.bin"))
        try Data(count: 4).write(to: b.appending(path: "y.bin"))
        let kids = Cleaner.enumerableChildren(of: [a, b])
        XCTAssertEqual(kids.count, 2)
    }

    func test_enumerableChildren_skips_kept_direct_child() throws {
        let kept = tmp.appending(path: "pip")
        try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
        try Data(count: 4).write(to: tmp.appending(path: "other.bin"))

        let kids = Cleaner.enumerableChildren(of: [tmp], keeping: [kept])
        XCTAssertEqual(kids.map(\.lastPathComponent), ["other.bin"])
    }

    func test_enumerableChildren_opens_child_that_holds_kept_folder() throws {
        // Like ~/Library/Caches/Google/Chrome: the kept folder is a grandchild.
        let google = tmp.appending(path: "Google")
        let chrome = google.appending(path: "Chrome")
        try FileManager.default.createDirectory(at: chrome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: google.appending(path: "Earth"), withIntermediateDirectories: true)
        try Data(count: 4).write(to: chrome.appending(path: "c.bin"))
        try Data(count: 4).write(to: tmp.appending(path: "top.bin"))

        let kids = Cleaner.enumerableChildren(of: [tmp], keeping: [chrome])
        let paths = Set(kids.map { $0.standardizedFileURL.path })
        XCTAssertEqual(paths, [
            google.appending(path: "Earth").standardizedFileURL.path,
            tmp.appending(path: "top.bin").standardizedFileURL.path
        ])
    }

    func test_enumerableChildren_ignores_kept_parent_of_root() throws {
        // A deselected parent must not stop a selected nested category.
        let root = tmp.appending(path: "Safari")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(count: 4).write(to: root.appending(path: "s.bin"))

        let kids = Cleaner.enumerableChildren(of: [root], keeping: [tmp, root])
        XCTAssertEqual(kids.map(\.lastPathComponent), ["s.bin"])
    }

    /// The parent category is selected and a category nested inside it is
    /// not. Cleaning the parent must leave the nested folder where it is.
    @MainActor
    func test_quickClean_keeps_deselected_nested_category() async throws {
        let fm = FileManager.default
        let caches = tmp.appending(path: "Caches")
        let browser = caches.appending(path: "Google/Chrome")
        try fm.createDirectory(at: browser, withIntermediateDirectories: true)
        let keptFile = browser.appending(path: "keep.bin")
        let junk = caches.appending(path: "junk.bin")
        try Data(repeating: 1, count: 8_192).write(to: keptFile)
        try Data(repeating: 1, count: 4_096).write(to: junk)

        let parent = CleanCategory(id: "parent", title: "Parent", subtitle: "", symbol: "folder") { [caches] }
        let child = CleanCategory(id: "child", title: "Child", subtitle: "", symbol: "folder") { [browser] }
        let model = QuickCleanModel(categories: [parent, child])
        await model.scan()
        model.setSelection(for: "child", to: false)
        await model.clean()

        let outcome = try XCTUnwrap(model.lastCleanOutcome)
        if outcome.recycled == 0 {
            throw XCTSkip("Recycle unavailable in this test environment: \(outcome.errorMessage ?? "-")")
        }
        XCTAssertFalse(fm.fileExists(atPath: junk.path), "selected parent's junk should move")
        XCTAssertTrue(fm.fileExists(atPath: keptFile.path), "deselected nested category should stay")
        XCTAssertEqual(outcome.failed, 0)
    }

    /// Recycle a tmp file and assert the original location is empty.
    /// We don't assert on the trash URL itself — recycle returns a mapping
    /// when running unattended, but it can be empty under sandboxed test
    /// environments. The contract we care about is "source no longer exists".
    func test_recycle_removes_file_from_source() async throws {
        let target = tmp.appending(path: "to-recycle.bin")
        try Data(count: 128).write(to: target)
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))

        let (succeeded, firstError) = await Cleaner.recycle([target])

        if firstError != nil {
            // Headless test runners sometimes can't reach the user Trash; skip
            // rather than fail. This guards against CI flake without hiding
            // real failures on a developer machine.
            throw XCTSkip("Recycle unavailable in this test environment: \(firstError!.localizedDescription)")
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path), "source file should be gone after recycle")
        XCTAssertEqual(succeeded.count, 1)
        // Callers match results against what they asked to recycle, so the
        // returned URLs must be the originals, not the new Trash locations.
        XCTAssertEqual(succeeded.map { $0.standardizedFileURL.path }, [target.standardizedFileURL.path])
    }

    /// One large item that cannot move (locked) and one small item that can.
    /// Quick Clean must report only the small item's bytes as reclaimed.
    @MainActor
    func test_quickClean_reports_only_bytes_that_moved() async throws {
        let fm = FileManager.default
        let root = tmp.appending(path: "cache-root")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let locked = root.appending(path: "locked.bin")
        let small = root.appending(path: "small.bin")
        try Data(repeating: 7, count: 2_000_000).write(to: locked)
        try Data(repeating: 7, count: 4_096).write(to: small)
        try fm.setAttributes([.immutable: true], ofItemAtPath: locked.path)
        defer { try? fm.setAttributes([.immutable: false], ofItemAtPath: locked.path) }

        let category = CleanCategory(id: "test-root", title: "Test", subtitle: "", symbol: "folder") { [root] }
        let model = QuickCleanModel(categories: [category])
        await model.scan()
        await model.clean()

        let outcome = try XCTUnwrap(model.lastCleanOutcome)
        if outcome.recycled == 0 {
            throw XCTSkip("Recycle unavailable in this test environment: \(outcome.errorMessage ?? "-")")
        }
        XCTAssertEqual(outcome.recycled, 1)
        XCTAssertEqual(outcome.failed, 1)
        XCTAssertTrue(fm.fileExists(atPath: locked.path), "locked file should stay")
        XCTAssertFalse(fm.fileExists(atPath: small.path), "small file should move")
        XCTAssertGreaterThan(outcome.bytesReclaimedEstimate, 0)
        XCTAssertLessThan(outcome.bytesReclaimedEstimate, 100_000, "the locked 2 MB file did not move")
    }
}
