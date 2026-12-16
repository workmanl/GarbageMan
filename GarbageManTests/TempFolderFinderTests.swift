import XCTest

final class TempFolderFinderTests: XCTestCase {

    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "TempFolderFinderTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeFolder(_ name: String, age: TimeInterval, childAge: TimeInterval? = nil) throws -> URL {
        let fm = FileManager.default
        let dir = root.appending(path: name)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if let childAge {
            let file = dir.appending(path: "child.txt")
            try Data("x".utf8).write(to: file)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -childAge)], ofItemAtPath: file.path)
        }
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: dir.path)
        return dir
    }

    func testFindsOnlyOldUnprotectedFolders() throws {
        let threeDays: TimeInterval = 3 * 24 * 3600
        _ = try makeFolder("old-build", age: threeDays, childAge: threeDays)
        _ = try makeFolder("fresh-build", age: 60, childAge: 60)
        _ = try makeFolder("claude-501", age: threeDays)
        _ = try makeFolder("com.apple.launchd.x", age: threeDays)
        // Folder itself old, but a child was written recently: still active.
        _ = try makeFolder("old-folder-new-child", age: threeDays, childAge: 60)
        // A plain old file is never a candidate.
        let file = root.appending(path: "old-file.txt")
        try Data("x".utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -threeDays)], ofItemAtPath: file.path)

        let found = TempFolderFinder.staleFolders(root: root).map(\.lastPathComponent)
        XCTAssertEqual(found, ["old-build"])
    }

    func testSkipsFoldersOwnedBySomeoneElse() throws {
        _ = try makeFolder("old-build", age: 3 * 24 * 3600)
        let found = TempFolderFinder.staleFolders(root: root, ownerUID: getuid() &+ 1)
        XCTAssertTrue(found.isEmpty)
    }

    func testMissingRootReturnsEmpty() {
        let missing = root.appending(path: "does-not-exist")
        XCTAssertTrue(TempFolderFinder.staleFolders(root: missing).isEmpty)
    }

    // MARK: - Full-depth check

    private let day: TimeInterval = 24 * 3600

    /// A build tree whose only file sits three levels below the folder.
    private func makeDeepTree(_ name: String = "build") throws -> (folder: URL, file: URL) {
        let folder = root.appending(path: name)
        let file = folder.appending(path: "Build/Products/Debug/app.o")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: file)
        return (folder, file)
    }

    private func setModified(_ url: URL, _ date: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    func testTreeWithOnlyOldItemsIsUntouched() throws {
        let tree = try makeDeepTree()
        XCTAssertTrue(TempFolderFinder.isUntouched(tree.folder, now: Date(timeIntervalSinceNow: 3 * day)))
        XCTAssertFalse(TempFolderFinder.isUntouched(tree.folder, now: Date(timeIntervalSinceNow: 1 * day)))
    }

    func testFileRewrittenDeepInsideCountsAsTouched() throws {
        let tree = try makeDeepTree()
        let threeDaysOn = Date(timeIntervalSinceNow: 3 * day)
        // Only the file's own date moves, as when a build overwrites it.
        try setModified(tree.file, Date(timeIntervalSinceNow: 2.5 * day))

        // The shallow check can't see it, so the full one has to.
        XCTAssertEqual(TempFolderFinder.staleFolders(root: root, now: threeDaysOn).map(\.lastPathComponent), ["build"])
        XCTAssertFalse(TempFolderFinder.isUntouched(tree.folder, now: threeDaysOn))
    }

    func testFolderChangedDeepInsideCountsAsTouched() throws {
        let tree = try makeDeepTree()
        try setModified(tree.file.deletingLastPathComponent(), Date(timeIntervalSinceNow: 2.5 * day))
        XCTAssertFalse(TempFolderFinder.isUntouched(tree.folder, now: Date(timeIntervalSinceNow: 3 * day)))
    }

    func testJustUnpackedFolderWithOldDatesCountsAsTouched() throws {
        let tree = try makeDeepTree()
        // What tar does: every item gets the modification date it was packed
        // with. Deepest first, so no later change bumps a parent's date.
        var url = tree.file
        while url.path != root.path {
            try setModified(url, Date(timeIntervalSinceNow: -300 * day))
            url = url.deletingLastPathComponent()
        }

        XCTAssertEqual(TempFolderFinder.staleFolders(root: root).map(\.lastPathComponent), ["build"])
        XCTAssertFalse(TempFolderFinder.isUntouched(tree.folder))
    }

    func testUnreadableSubfolderCountsAsTouched() throws {
        let tree = try makeDeepTree()
        let locked = tree.file.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        XCTAssertFalse(TempFolderFinder.isUntouched(tree.folder, now: Date(timeIntervalSinceNow: 3 * day)))
    }

    func testLinkedFolderIsNotFollowed() throws {
        let tree = try makeDeepTree()
        let active = try makeDeepTree("active")
        try setModified(active.file, Date(timeIntervalSinceNow: 2.5 * day))
        try FileManager.default.createSymbolicLink(
            at: tree.folder.appending(path: "link"), withDestinationURL: active.folder)

        XCTAssertTrue(TempFolderFinder.isUntouched(tree.folder, now: Date(timeIntervalSinceNow: 3 * day)))
    }

    func testMissingFolderIsNotUntouched() {
        XCTAssertFalse(TempFolderFinder.isUntouched(root.appending(path: "gone"), now: Date(timeIntervalSinceNow: 3 * day)))
    }

    // MARK: - Quick Clean

    /// Rejects a folder that holds a file named `in-use`.
    private func category(_ folders: [URL]) -> CleanCategory {
        CleanCategory(
            id: "temp", title: "Temp", subtitle: "", symbol: "folder",
            recyclesRootsDirectly: true,
            verifyPath: { !FileManager.default.fileExists(atPath: $0.appending(path: "in-use").path) }
        ) { folders }
    }

    @MainActor
    func testScanLeavesOutFoldersThatFailTheCheck() async throws {
        let idle = try makeDeepTree("idle").folder
        let busy = try makeDeepTree("busy").folder
        try Data("x".utf8).write(to: busy.appending(path: "in-use"))

        let mixed = QuickCleanModel(categories: [category([busy, idle])])
        await mixed.scan()
        XCTAssertEqual(mixed.rows[0].pathSizes.map(\.url), [idle])
        XCTAssertEqual(mixed.rows[0].primaryPath, idle)

        let onlyBusy = QuickCleanModel(categories: [category([busy])])
        await onlyBusy.scan()
        XCTAssertFalse(onlyBusy.rows[0].hasResolvedPaths)
        XCTAssertNil(onlyBusy.rows[0].primaryPath)
        XCTAssertFalse(onlyBusy.hasCleanableSelection)
    }

    @MainActor
    func testCleanKeepsAFolderThatCameBackIntoUseAfterTheScan() async throws {
        let folder = try makeDeepTree().folder
        let model = QuickCleanModel(categories: [category([folder])])
        await model.scan()
        XCTAssertTrue(model.hasCleanableSelection)

        try Data("x".utf8).write(to: folder.appending(path: "in-use"))
        await model.clean()

        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertEqual(model.lastCleanOutcome?.recycled, 0)
        XCTAssertEqual(model.lastCleanOutcome?.failed, 0)
    }

    func testTempRowUsesTheFullDepthCheck() throws {
        let tree = try makeDeepTree()
        let verify = try XCTUnwrap(CleanCategory.staleTempFolders.verifyPath)
        XCTAssertFalse(verify(tree.folder), "just created")
    }
}
