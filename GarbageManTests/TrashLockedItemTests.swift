import Darwin
import XCTest

/// Empty Trash with locked items (Finder's Get Info > Locked, `chflags uchg`).
final class TrashLockedItemTests: XCTestCase {

    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "GarbageManTrashLockedTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        // Locked files and read-only folders would block the cleanup.
        unlockAll(tmp)
        try? FileManager.default.removeItem(at: tmp)
    }

    private func unlockAll(_ root: URL) {
        let fm = FileManager.default
        _ = chflags(root.path, 0)
        _ = chmod(root.path, 0o755)
        guard let walk = fm.enumerator(at: root, includingPropertiesForKeys: nil, options: [], errorHandler: { _, _ in true }) else { return }
        for case let item as URL in walk {
            _ = lchflags(item.path, 0)
            if (try? fm.destinationOfSymbolicLink(atPath: item.path)) == nil { _ = chmod(item.path, 0o755) }
        }
    }

    private func write(_ bytes: Int, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: bytes).write(to: url)
    }

    private func lock(_ url: URL) throws {
        XCTAssertEqual(chflags(url.path, UInt32(UF_IMMUTABLE)), 0, "could not lock \(url.path)")
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    func test_locked_file_is_reported_as_locked_not_as_an_error() throws {
        let locked = tmp.appending(path: "locked.txt")
        let plain = tmp.appending(path: "plain.bin")
        try write(4096, to: locked)
        try write(4096, to: plain)
        try lock(locked)

        let outcome = TrashEmptier.empty(root: tmp)

        XCTAssertEqual(outcome.removed, 1)
        XCTAssertEqual(outcome.locked, 1)
        XCTAssertEqual(outcome.failed, 0)
        XCTAssertNil(outcome.firstError, "a locked item alone should not show the system's permission message")
        XCTAssertTrue(exists(locked))
        XCTAssertFalse(exists(plain))
    }

    func test_folder_with_a_locked_file_counts_the_space_that_was_freed() throws {
        // `removeItem` deletes the other files before it reaches the locked
        // one, so most of the folder's space is freed even though it fails.
        let folder = tmp.appending(path: "folder")
        let locked = folder.appending(path: "a-locked.txt")
        try write(4096, to: locked)
        try write(200_000, to: folder.appending(path: "b.bin"))
        try write(200_000, to: folder.appending(path: "sub/c.bin"))
        try lock(locked)

        let outcome = TrashEmptier.empty(root: tmp)

        XCTAssertEqual(outcome.removed, 0)
        XCTAssertEqual(outcome.locked, 1)
        XCTAssertEqual(outcome.failed, 0)
        XCTAssertTrue(exists(locked))
        // Whatever removeItem got to before it stopped must be counted.
        let gone = ["b.bin", "sub/c.bin"].filter { !exists(folder.appending(path: $0)) }
        XCTAssertFalse(gone.isEmpty, "expected removeItem to delete an unlocked file before stopping")
        XCTAssertGreaterThanOrEqual(outcome.bytesReclaimed, UInt64(gone.count * 200_000))
        XCTAssertLessThan(outcome.bytesReclaimed, 420_000)
    }

    func test_other_failures_still_report_the_error() throws {
        // A read-only folder: its file can't be unlinked, and nothing is locked.
        let folder = tmp.appending(path: "readonly")
        try write(4096, to: folder.appending(path: "file.bin"))
        XCTAssertEqual(chmod(folder.path, 0o555), 0)

        let outcome = TrashEmptier.empty(root: tmp)

        XCTAssertEqual(outcome.removed, 0)
        XCTAssertEqual(outcome.failed, 1)
        XCTAssertEqual(outcome.locked, 0)
        XCTAssertNotNil(outcome.firstError)
        XCTAssertEqual(outcome.bytesReclaimed, 0)
    }

    func test_containsLockedItem_finds_nested_locks_only() throws {
        let plain = tmp.appending(path: "plain")
        try write(10, to: plain.appending(path: "x"))
        XCTAssertFalse(TrashEmptier.containsLockedItem(plain))

        let nested = tmp.appending(path: "nested")
        let deep = nested.appending(path: "one/two/deep.txt")
        try write(10, to: deep)
        try lock(deep)
        XCTAssertTrue(TrashEmptier.containsLockedItem(nested))

        let lockedFolder = tmp.appending(path: "lockedFolder")
        try FileManager.default.createDirectory(at: lockedFolder, withIntermediateDirectories: true)
        try lock(lockedFolder)
        XCTAssertTrue(TrashEmptier.containsLockedItem(lockedFolder))
    }

    func test_containsLockedItem_does_not_follow_symlinks() throws {
        let outside = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "GarbageManTrashLockedTarget-\(UUID().uuidString)")
        try write(10, to: outside.appending(path: "locked.txt"))
        try lock(outside.appending(path: "locked.txt"))
        defer {
            unlockAll(outside)
            try? FileManager.default.removeItem(at: outside)
        }
        let link = tmp.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)

        XCTAssertFalse(TrashEmptier.containsLockedItem(link))

        let outcome = TrashEmptier.empty(root: tmp)
        XCTAssertEqual(outcome.removed, 1)
        XCTAssertEqual(outcome.locked, 0)
        XCTAssertTrue(exists(outside.appending(path: "locked.txt")))
    }
}
