import XCTest

/// Holds each request until the test releases it, so a test can decide which
/// scan or uninstall finishes first.
@MainActor
private final class Gate {
    private var waiting: [String: CheckedContinuation<Void, Never>] = [:]

    func wait(for url: URL) async {
        await withCheckedContinuation { waiting[url.path] = $0 }
    }

    func isWaiting(on url: URL) -> Bool { waiting[url.path] != nil }

    func release(_ url: URL) {
        waiting.removeValue(forKey: url.path)?.resume()
    }
}

/// No test here touches the real Library folders or the Trash: leftovers,
/// sizes and recycling are all injected.
@MainActor
final class UninstallerModelTests: XCTestCase {

    private var tmp: URL!
    private var appA: URL!
    private var appB: URL!
    private let filesA = URL(fileURLWithPath: "/Users/test/Library/Caches/com.example.alpha")
    private let filesB = URL(fileURLWithPath: "/Users/test/Library/Caches/com.example.bravo")

    override func setUpWithError() throws {
        tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "GarbageManUninstallerModel-\(UUID().uuidString)")
        appA = try makeApp("Alpha", id: "com.example.alpha")
        appB = try makeApp("Bravo", id: "com.example.bravo")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    private func makeApp(_ name: String, id: String) throws -> URL {
        let app = tmp.appending(path: "\(name).app", directoryHint: .isDirectory)
        let contents = app.appending(path: "Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": id, "CFBundleName": name, "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appending(path: "Info.plist"))
        return app
    }

    private func leftover(_ url: URL) -> LeftoverFinder.Leftover {
        LeftoverFinder.Leftover(url: url, kind: .directory, groupTitle: "User · Caches")
    }

    private func makeModel(
        sizing: Gate,
        recycler: @escaping ([URL]) async -> (succeeded: [URL], firstError: Error?) = { _ in
            XCTFail("nothing should be recycled")
            return ([], nil)
        }
    ) -> UninstallerModel {
        let byID = ["com.example.alpha": leftover(filesA), "com.example.bravo": leftover(filesB)]
        return UninstallerModel(
            findLeftovers: { byID[$0.bundleIdentifier].map { [$0] } ?? [] },
            sizer: { await sizing.wait(for: $0); return 100 },
            recycler: recycler
        )
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<2_000 where !condition() { try? await Task.sleep(for: .milliseconds(1)) }
        XCTAssertTrue(condition(), "timed out waiting")
    }

    func test_scan_lists_the_dropped_apps_leftovers() async {
        let sizing = Gate()
        let model = makeModel(sizing: sizing)

        let drop = Task { await model.acceptDrop(urls: [appA]) }
        await waitUntil { sizing.isWaiting(on: filesA) }
        XCTAssertEqual(model.phase, .scanning)
        sizing.release(filesA)
        await drop.value

        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.bundle?.bundleIdentifier, "com.example.alpha")
        XCTAssertEqual(model.rows.map(\.leftover.url), [filesA])
        XCTAssertEqual(model.rows.map(\.size), [100])
    }

    /// Two apps dropped together: the first app's scan finishes last. Its
    /// files used to replace the second app's list, ticked and ready to trash.
    func test_slow_scan_of_an_earlier_app_does_not_replace_the_current_list() async {
        let sizing = Gate()
        let model = makeModel(sizing: sizing)

        let first = Task { await model.acceptDrop(urls: [appA]) }
        await waitUntil { sizing.isWaiting(on: filesA) }
        let second = Task { await model.acceptDrop(urls: [appB]) }
        await waitUntil { sizing.isWaiting(on: filesB) }

        sizing.release(filesB)
        await second.value
        sizing.release(filesA)
        await first.value

        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.bundle?.bundleIdentifier, "com.example.bravo")
        XCTAssertEqual(model.rows.map(\.leftover.url), [filesB])
    }

    /// The earlier scan finishes first: the current app is still being
    /// scanned, so nothing may be offered for removal yet.
    func test_earlier_scan_finishing_first_does_not_end_the_current_scan() async {
        let sizing = Gate()
        let model = makeModel(sizing: sizing)

        let first = Task { await model.acceptDrop(urls: [appA]) }
        await waitUntil { sizing.isWaiting(on: filesA) }
        let second = Task { await model.acceptDrop(urls: [appB]) }
        await waitUntil { sizing.isWaiting(on: filesB) }

        sizing.release(filesA)
        await first.value
        XCTAssertEqual(model.phase, .scanning)
        XCTAssertTrue(model.rows.isEmpty)

        sizing.release(filesB)
        await second.value
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.rows.map(\.leftover.url), [filesB])
    }

    func test_choose_another_during_a_scan_returns_to_the_drop_zone() async {
        let sizing = Gate()
        let model = makeModel(sizing: sizing)

        let drop = Task { await model.acceptDrop(urls: [appA]) }
        await waitUntil { sizing.isWaiting(on: filesA) }
        model.clear()
        sizing.release(filesA)
        await drop.value

        XCTAssertEqual(model.phase, .empty)
        XCTAssertNil(model.bundle)
        XCTAssertTrue(model.rows.isEmpty)
    }

    /// "Choose Another" while the files are moving: the result is still
    /// reported, but it must not mark the next app as done.
    func test_uninstall_finishing_after_choose_another_leaves_the_next_app_alone() async {
        let sizing = Gate()
        let recycling = Gate()
        let app = appA!
        var recycled: [URL] = []
        let model = makeModel(sizing: sizing, recycler: { urls in
            recycled = urls
            await recycling.wait(for: app)
            return (urls, nil)
        })

        let dropA = Task { await model.acceptDrop(urls: [appA]) }
        await waitUntil { sizing.isWaiting(on: filesA) }
        sizing.release(filesA)
        await dropA.value

        let uninstall = Task { await model.uninstall() }
        await waitUntil { recycling.isWaiting(on: app) }
        XCTAssertEqual(model.phase, .uninstalling)

        model.clear()
        let dropB = Task { await model.acceptDrop(urls: [appB]) }
        await waitUntil { sizing.isWaiting(on: filesB) }

        recycling.release(app)
        await uninstall.value
        XCTAssertEqual(model.phase, .scanning)
        XCTAssertEqual(recycled.map(\.path), [appA.path, filesA.path])
        XCTAssertEqual(model.lastOutcome?.recycled, 2)

        sizing.release(filesB)
        await dropB.value
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.rows.map(\.leftover.url), [filesB])
    }

    /// The user kept the app and removed only its files. Clearing resets the
    /// checkbox, which must not turn into "the app was not moved".
    func test_choose_another_during_uninstall_keeps_the_app_choice_in_the_outcome() async {
        let sizing = Gate()
        let recycling = Gate()
        let files = filesA
        let model = makeModel(sizing: sizing, recycler: { urls in
            await recycling.wait(for: files)
            return (urls, nil)
        })

        let drop = Task { await model.acceptDrop(urls: [appA]) }
        await waitUntil { sizing.isWaiting(on: filesA) }
        sizing.release(filesA)
        await drop.value
        model.includeAppItself = false

        let uninstall = Task { await model.uninstall() }
        await waitUntil { recycling.isWaiting(on: files) }
        model.clear()
        recycling.release(files)
        await uninstall.value

        XCTAssertEqual(model.phase, .empty)
        XCTAssertEqual(model.lastOutcome?.recycled, 1)
        XCTAssertEqual(model.lastOutcome?.appLeftInstalled, false)
    }
}
