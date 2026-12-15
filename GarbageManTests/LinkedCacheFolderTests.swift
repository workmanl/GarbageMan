import XCTest

/// Cache folders that were moved elsewhere (often an external SSD) and
/// linked back with a symlink.
final class LinkedCacheFolderTests: XCTestCase {

    private let fm = FileManager.default
    private var tmp: URL!
    private var caches: URL!
    private var ssd: URL!

    override func setUpWithError() throws {
        tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "GarbageManLinked-\(UUID().uuidString)")
        caches = tmp.appending(path: "home/Library/Caches")
        ssd = tmp.appending(path: "ssd")
        try fm.createDirectory(at: caches, withIntermediateDirectories: true)
        try fm.createDirectory(at: ssd, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: tmp)
    }

    private func write(_ url: URL, _ bytes: Int) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: url)
    }

    private func category(_ id: String, _ paths: [URL]) -> CleanCategory {
        CleanCategory(id: id, title: id, subtitle: "", symbol: "folder") { paths }
    }

    private func names(_ urls: [URL]) -> Set<String> { Set(urls.map(\.lastPathComponent)) }

    /// `~/Library/Caches/Tool` linked to a folder on the "SSD".
    private func linkTool(bytes: Int = 1_000_000) throws -> URL {
        try write(ssd.appending(path: "Tool/data.bin"), bytes)
        let link = caches.appending(path: "Tool")
        try fm.createSymbolicLink(at: link, withDestinationURL: ssd.appending(path: "Tool"))
        return link
    }

    private func cleanOrSkip(_ model: QuickCleanModel) async throws -> QuickCleanModel.CleanOutcome {
        await model.clean()
        let last = await model.lastCleanOutcome
        let outcome = try XCTUnwrap(last)
        if outcome.recycled == 0, let message = outcome.errorMessage {
            throw XCTSkip("Recycle unavailable in this test environment: \(message)")
        }
        return outcome
    }

    // MARK: - Size and clean

    @MainActor
    func test_linked_root_is_sized_and_cleaned_and_the_link_stays() async throws {
        let link = try linkTool()
        let model = QuickCleanModel(categories: [category("tool", [link])])
        await model.scan()
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(model.rows[0].size), 1_000_000)
        XCTAssertTrue(model.rows[0].unreadablePaths.isEmpty)

        let outcome = try await cleanOrSkip(model)
        XCTAssertEqual(outcome.recycled, 1)
        XCTAssertGreaterThanOrEqual(outcome.bytesReclaimedEstimate, 1_000_000)
        XCTAssertFalse(fm.fileExists(atPath: ssd.appending(path: "Tool/data.bin").path))
        XCTAssertNoThrow(try fm.destinationOfSymbolicLink(atPath: link.path), "the link should stay")
        XCTAssertTrue(fm.fileExists(atPath: link.path), "and still lead to a folder")
    }

    /// Both rows checked: User Caches must not trash the link before the
    /// tool's own row gets to clean the folder behind it.
    @MainActor
    func test_cleaning_the_enclosing_folder_leaves_the_link_for_its_own_row() async throws {
        let link = try linkTool()
        try write(caches.appending(path: "junk.bin"), 4_096)
        let model = QuickCleanModel(categories: [category("caches", [caches]), category("tool", [link])])
        await model.scan()
        // The scan of Caches doesn't include the linked folder, so both count.
        let sizes = model.rows.compactMap(\.size)
        XCTAssertEqual(model.totalSelectedBytes, sizes.reduce(0, +))

        let outcome = try await cleanOrSkip(model)
        XCTAssertEqual(outcome.recycled, 2)
        XCTAssertFalse(fm.fileExists(atPath: caches.appending(path: "junk.bin").path))
        XCTAssertFalse(fm.fileExists(atPath: ssd.appending(path: "Tool/data.bin").path))
        XCTAssertNoThrow(try fm.destinationOfSymbolicLink(atPath: link.path))
    }

    @MainActor
    func test_unchecked_linked_folder_is_kept_and_not_subtracted() async throws {
        let link = try linkTool()
        try write(caches.appending(path: "junk.bin"), 4_096)
        let model = QuickCleanModel(categories: [category("caches", [caches]), category("tool", [link])])
        await model.scan()
        model.setSelection(for: "tool", to: false)
        XCTAssertEqual(model.totalSelectedBytes, try XCTUnwrap(model.rows[0].size))

        let outcome = try await cleanOrSkip(model)
        XCTAssertEqual(outcome.recycled, 1)
        XCTAssertTrue(fm.fileExists(atPath: link.appending(path: "data.bin").path))
    }

    /// The drive is unplugged: the link is broken but must survive.
    @MainActor
    func test_cleaning_the_enclosing_folder_leaves_a_link_to_a_missing_drive() async throws {
        let link = try linkTool()
        try fm.moveItem(at: ssd, to: tmp.appending(path: "unplugged"))
        try write(caches.appending(path: "junk.bin"), 4_096)
        let model = QuickCleanModel(categories: [category("caches", [caches]), category("tool", [link])])
        await model.scan()

        let outcome = try await cleanOrSkip(model)
        XCTAssertEqual(outcome.recycled, 1)
        XCTAssertNoThrow(try fm.destinationOfSymbolicLink(atPath: link.path))
    }

    // MARK: - Kept folders seen through links

    func test_kept_folder_inside_a_linked_root_is_kept() throws {
        // The whole Caches folder is linked; pip inside it is unchecked.
        let linked = tmp.appending(path: "home/LinkedCaches")
        try write(ssd.appending(path: "Caches/pip/wheel.bin"), 10)
        try write(ssd.appending(path: "Caches/other/x.bin"), 10)
        try fm.createSymbolicLink(at: linked, withDestinationURL: ssd.appending(path: "Caches"))

        let kids = Cleaner.enumerableChildren(of: [linked], keeping: [linked.appending(path: "pip")])
        XCTAssertEqual(names(kids), ["other"])
    }

    func test_kept_folder_linked_into_the_cleaned_folder_is_kept() throws {
        // ~/.npm is a link to a folder inside the one being cleaned.
        let npm = tmp.appending(path: "home/.npm")
        try write(caches.appending(path: "npm/pkg.bin"), 10)
        try write(caches.appending(path: "other/x.bin"), 10)
        try fm.createSymbolicLink(at: npm, withDestinationURL: caches.appending(path: "npm"))

        XCTAssertEqual(names(Cleaner.enumerableChildren(of: [caches], keeping: [npm])), ["other"])
    }

    func test_kept_folder_is_found_when_both_folders_are_linked_to_one_drive() throws {
        // Caches -> ssd/Caches and ~/.npm -> ssd/Caches/npm.
        let linked = tmp.appending(path: "home/LinkedCaches")
        let npm = tmp.appending(path: "home/.npm")
        try write(ssd.appending(path: "Caches/npm/pkg.bin"), 10)
        try write(ssd.appending(path: "Caches/other/x.bin"), 10)
        try fm.createSymbolicLink(at: linked, withDestinationURL: ssd.appending(path: "Caches"))
        try fm.createSymbolicLink(at: npm, withDestinationURL: ssd.appending(path: "Caches/npm"))

        XCTAssertEqual(names(Cleaner.enumerableChildren(of: [linked], keeping: [npm])), ["other"])
    }

    func test_link_that_leads_to_a_kept_folder_stays() throws {
        // Like ~/Library/Caches/Google linked elsewhere, with Chrome kept.
        try write(ssd.appending(path: "Google/Chrome/c.bin"), 10)
        try write(ssd.appending(path: "Google/Earth/e.bin"), 10)
        try write(caches.appending(path: "junk.bin"), 10)
        let google = caches.appending(path: "Google")
        try fm.createSymbolicLink(at: google, withDestinationURL: ssd.appending(path: "Google"))

        let kids = Cleaner.enumerableChildren(of: [caches], keeping: [google.appending(path: "Chrome")])
        XCTAssertEqual(names(kids), ["junk.bin"])
    }

    // MARK: - What is not followed

    func test_links_to_home_its_parents_and_whole_volumes_are_not_followed() throws {
        let home = tmp.appending(path: "home")
        try write(home.appending(path: "Documents/important.txt"), 10)
        for (name, target) in [("toHome", home), ("toParent", tmp!), ("toVolume", URL(fileURLWithPath: "/"))] {
            let link = caches.appending(path: name)
            try fm.createSymbolicLink(at: link, withDestinationURL: target)
            XCTAssertEqual(Cleaner.folderToRead(forRoot: link, home: home), link, name)
        }
        // With the real home folder: nothing is listed, so nothing is cleaned.
        let realHome = caches.appending(path: "realHome")
        try fm.createSymbolicLink(at: realHome, withDestinationURL: fm.homeDirectoryForCurrentUser)
        XCTAssertTrue(Cleaner.enumerableChildren(of: [realHome, caches.appending(path: "toVolume")]).isEmpty)
    }

    func test_plain_and_broken_roots_are_read_as_given() throws {
        XCTAssertEqual(Cleaner.folderToRead(forRoot: caches), caches)
        // The drive is not connected.
        let broken = caches.appending(path: "Gone")
        try fm.createSymbolicLink(at: broken, withDestinationURL: ssd.appending(path: "unplugged"))
        XCTAssertTrue(Cleaner.enumerableChildren(of: [broken]).isEmpty)
        XCTAssertTrue(category("gone", [broken]).resolvedPaths().isEmpty)
    }

    func test_links_inside_a_root_are_moved_not_followed() throws {
        try write(ssd.appending(path: "Other/data.bin"), 10)
        try fm.createSymbolicLink(at: caches.appending(path: "Other"), withDestinationURL: ssd.appending(path: "Other"))
        let kids = Cleaner.enumerableChildren(of: [caches])
        XCTAssertEqual(kids.map { $0.standardizedFileURL.path }, [caches.appending(path: "Other").standardizedFileURL.path])
    }

    func test_linked_deno_folder_still_keeps_location_data() throws {
        let home = tmp.appending(path: "home")
        try write(ssd.appending(path: "deno/npm/pkg.bin"), 10)
        try write(ssd.appending(path: "deno/location_data/kv.sqlite3"), 10)
        try fm.createSymbolicLink(at: caches.appending(path: "deno"), withDestinationURL: ssd.appending(path: "deno"))
        XCTAssertEqual(names(CleanCategory.denoCacheItems(home: home)), ["npm"])
    }
}
