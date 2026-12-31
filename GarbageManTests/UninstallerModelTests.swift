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

/// Records every URL the model asks to size.
@MainActor
private final class SizeLog {
    private(set) var urls: [URL] = []
    func record(_ url: URL) { urls.append(url) }
    func count(of url: URL) -> Int { urls.filter { $0.path == url.path }.count }
}

/// Stands in for the apps that are open, and records quit requests.
@MainActor
private final class OpenApps {
    var ids: Set<String>
    private(set) var quitRequests: [String] = []
    /// When true, an app closes as soon as it is asked to quit.
    var quitsWhenAsked = true
    /// The names macOS shows for each open app's parts. An app missing here
    /// is named by its display name.
    var names: [String: [String]] = [:]

    init(_ ids: Set<String> = []) { self.ids = ids }

    func isRunning(_ app: AppBundle) -> Bool { ids.contains(app.bundleIdentifier) }

    func openNames(_ app: AppBundle) -> [String] {
        isRunning(app) ? (names[app.bundleIdentifier] ?? [app.displayName]) : []
    }

    func askToQuit(_ app: AppBundle) {
        quitRequests.append(app.bundleIdentifier)
        if quitsWhenAsked { ids.remove(app.bundleIdentifier) }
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
        },
        protection: @escaping (URL) -> UninstallerModel.AppProtection? = { _ in nil }
    ) -> UninstallerModel {
        let byID = ["com.example.alpha": leftover(filesA), "com.example.bravo": leftover(filesB)]
        return UninstallerModel(
            findLeftovers: { byID[$0.bundleIdentifier].map { [$0] } ?? [] },
            sizer: { url in
                // The app itself is sized at once; its leftovers wait on the gate.
                if url.pathExtension == "app" { return 5_000 }
                await sizing.wait(for: url)
                return 100
            },
            recycler: recycler,
            protection: protection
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

    // MARK: - App size

    /// The app's size used to be walked on the main actor every time the
    /// view read it (twice per redraw), freezing the window for seconds per
    /// click on a large app. It is now measured once, during the scan.
    func test_app_is_sized_once_during_the_scan_not_on_every_read() async {
        let log = SizeLog()
        let app = appA!
        let model = UninstallerModel(
            findLeftovers: { [found = leftover(filesA)] _ in [found] },
            sizer: { url in
                await log.record(url)
                return url.pathExtension == "app" ? 7_000 : 100
            },
            recycler: { urls in (urls, nil) }
        )

        await model.acceptDrop(urls: [app])
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.approxAppSize, 7_000)
        XCTAssertEqual(model.totalSelectedBytes, 7_100)

        // Reads and clicks, as SwiftUI does on every redraw.
        for _ in 0..<5 { _ = model.totalSelectedBytes; _ = model.approxAppSize }
        model.setSelection(for: filesA.path, false)
        XCTAssertEqual(model.totalSelectedBytes, 7_000)
        model.includeAppItself = false
        XCTAssertEqual(model.totalSelectedBytes, 0)
        model.includeAppItself = true
        model.setSelection(for: filesA.path, true)

        XCTAssertEqual(log.count(of: app), 1, "the app should be sized exactly once")

        await model.uninstall()
        XCTAssertEqual(model.lastOutcome?.bytesReclaimedEstimate, 7_100)
    }

    /// Nothing is offered until the app's own size is known too.
    func test_scan_is_not_ready_until_the_app_is_sized() async {
        let sizing = Gate()
        let app = appA!
        let model = UninstallerModel(
            findLeftovers: { [found = leftover(filesA)] _ in [found] },
            sizer: { await sizing.wait(for: $0); return $0.pathExtension == "app" ? 7_000 : 100 },
            recycler: { _ in XCTFail("nothing should be recycled"); return ([], nil) }
        )

        let drop = Task { await model.acceptDrop(urls: [app]) }
        await waitUntil { sizing.isWaiting(on: app) && sizing.isWaiting(on: filesA) }
        sizing.release(filesA)
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(model.phase, .scanning)
        XCTAssertEqual(model.approxAppSize, 0)

        sizing.release(app)
        await drop.value
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.approxAppSize, 7_000)
    }

    /// A slow size of an earlier app must not end up beside the current app.
    func test_slow_app_size_of_an_earlier_app_is_dropped() async {
        let sizing = Gate()
        let a = appA!, b = appB!
        let model = UninstallerModel(
            findLeftovers: { _ in [] },
            sizer: { url in
                await sizing.wait(for: url)
                return url.path == a.path ? 9_000_000 : 3_000
            },
            recycler: { _ in XCTFail("nothing should be recycled"); return ([], nil) }
        )

        let first = Task { await model.acceptDrop(urls: [a]) }
        await waitUntil { sizing.isWaiting(on: a) }
        let second = Task { await model.acceptDrop(urls: [b]) }
        await waitUntil { sizing.isWaiting(on: b) }

        sizing.release(b)
        await second.value
        sizing.release(a)
        await first.value

        XCTAssertEqual(model.bundle?.bundleIdentifier, "com.example.bravo")
        XCTAssertEqual(model.approxAppSize, 3_000)
    }

    func test_choose_another_resets_the_app_size() async {
        let model = UninstallerModel(
            findLeftovers: { _ in [] },
            sizer: { _ in 7_000 },
            recycler: { _ in ([], nil) }
        )
        await model.acceptDrop(urls: [appA])
        XCTAssertEqual(model.approxAppSize, 7_000)
        model.clear()
        XCTAssertEqual(model.approxAppSize, 0)
        XCTAssertEqual(model.totalSelectedBytes, 0)
    }

    // MARK: - App still open

    private func makeModel(open: OpenApps) -> UninstallerModel {
        UninstallerModel(
            findLeftovers: { [found = leftover(filesA)] _ in [found] },
            sizer: { _ in 100 },
            recycler: { urls in (urls, nil) },
            isRunning: { open.isRunning($0) },
            quitter: { open.askToQuit($0) },
            openNames: { open.openNames($0) }
        )
    }

    /// An open app writes its settings and caches back after they are moved,
    /// so the user is warned before uninstalling it.
    func test_an_open_app_is_flagged_when_the_scan_finishes() async {
        let open = OpenApps(["com.example.alpha"])
        let model = makeModel(open: open)

        await model.acceptDrop(urls: [appA])
        XCTAssertTrue(model.appIsRunning)

        await model.acceptDrop(urls: [appB])
        XCTAssertFalse(model.appIsRunning, "Bravo is not open")
        XCTAssertTrue(open.quitRequests.isEmpty, "nothing is quit without the user asking")
    }

    func test_refresh_sees_an_app_opened_or_quit_after_the_drop() async {
        let open = OpenApps()
        let model = makeModel(open: open)
        await model.acceptDrop(urls: [appA])
        XCTAssertFalse(model.appIsRunning)

        open.ids.insert("com.example.alpha")
        model.refreshRunningState()
        XCTAssertTrue(model.appIsRunning)

        open.ids.remove("com.example.alpha")
        model.refreshRunningState()
        XCTAssertFalse(model.appIsRunning)
    }

    func test_quit_asks_the_app_to_quit_and_clears_the_warning_once_it_closes() async {
        let open = OpenApps(["com.example.alpha"])
        let model = makeModel(open: open)
        await model.acceptDrop(urls: [appA])

        await model.quitApp(timeout: .seconds(2), pollEvery: .milliseconds(5))

        XCTAssertEqual(open.quitRequests, ["com.example.alpha"])
        XCTAssertFalse(model.appIsRunning)
        XCTAssertFalse(model.isQuittingApp)
    }

    /// An app with unsaved work can stay open while it asks the user. The
    /// warning must stay until it has really gone.
    func test_an_app_that_stays_open_keeps_the_warning() async {
        let open = OpenApps(["com.example.alpha"])
        open.quitsWhenAsked = false
        let model = makeModel(open: open)
        await model.acceptDrop(urls: [appA])

        await model.quitApp(timeout: .milliseconds(40), pollEvery: .milliseconds(5))

        XCTAssertEqual(open.quitRequests, ["com.example.alpha"])
        XCTAssertTrue(model.appIsRunning)
        XCTAssertFalse(model.isQuittingApp, "the Quit button comes back so the user can try again")
    }

    /// The app closes a little while after being asked, as real apps do.
    func test_quit_waits_for_an_app_that_takes_a_moment_to_close() async {
        let open = OpenApps(["com.example.alpha"])
        open.quitsWhenAsked = false
        let model = makeModel(open: open)
        await model.acceptDrop(urls: [appA])

        let quit = Task { await model.quitApp(timeout: .seconds(2), pollEvery: .milliseconds(5)) }
        await waitUntil { model.isQuittingApp }
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(model.isQuittingApp)
        open.ids.remove("com.example.alpha")
        await quit.value

        XCTAssertFalse(model.appIsRunning)
        XCTAssertFalse(model.isQuittingApp)
    }

    func test_quit_does_nothing_when_the_app_is_not_open() async {
        let open = OpenApps()
        let model = makeModel(open: open)
        await model.acceptDrop(urls: [appA])

        await model.quitApp(timeout: .milliseconds(40), pollEvery: .milliseconds(5))

        XCTAssertTrue(open.quitRequests.isEmpty)
        XCTAssertFalse(model.isQuittingApp)
    }

    /// "Choose Another" while waiting for one app to quit: the next app must
    /// not inherit its warning or its spinner.
    func test_choose_another_while_quitting_leaves_the_next_app_alone() async {
        let open = OpenApps(["com.example.alpha"])
        open.quitsWhenAsked = false
        let model = makeModel(open: open)
        await model.acceptDrop(urls: [appA])

        let quit = Task { await model.quitApp(timeout: .seconds(2), pollEvery: .milliseconds(5)) }
        await waitUntil { model.isQuittingApp }
        model.clear()
        XCTAssertFalse(model.appIsRunning)
        XCTAssertFalse(model.isQuittingApp)

        await model.acceptDrop(urls: [appB])
        await quit.value
        XCTAssertEqual(model.bundle?.bundleIdentifier, "com.example.bravo")
        XCTAssertFalse(model.appIsRunning)
        XCTAssertFalse(model.isQuittingApp)
    }

    // MARK: - Quit that did not finish

    /// The wait ended with the app still open: the warning must say why it
    /// may have stayed (a question on screen, or a login item macOS reopens).
    func test_an_app_that_stays_open_after_quit_is_marked_as_not_quitting() async {
        let open = OpenApps(["com.example.alpha"])
        open.quitsWhenAsked = false
        let model = makeModel(open: open)
        await model.acceptDrop(urls: [appA])
        XCTAssertFalse(model.quitDidNotFinish, "no Quit asked yet")

        await model.quitApp(timeout: .milliseconds(40), pollEvery: .milliseconds(5))

        XCTAssertTrue(model.appIsRunning)
        XCTAssertTrue(model.quitDidNotFinish)
    }

    func test_an_app_that_quits_is_not_marked() async {
        let open = OpenApps(["com.example.alpha"])
        let model = makeModel(open: open)
        await model.acceptDrop(urls: [appA])

        await model.quitApp(timeout: .seconds(2), pollEvery: .milliseconds(5))

        XCTAssertFalse(model.quitDidNotFinish)
    }

    /// The user finishes quitting it by hand (answers the save question);
    /// the next look clears the note along with the warning.
    func test_refresh_clears_the_note_once_the_app_has_gone() async {
        let open = OpenApps(["com.example.alpha"])
        open.quitsWhenAsked = false
        let model = makeModel(open: open)
        await model.acceptDrop(urls: [appA])
        await model.quitApp(timeout: .milliseconds(40), pollEvery: .milliseconds(5))

        model.refreshRunningState()
        XCTAssertTrue(model.quitDidNotFinish, "still open, so the note stays")

        open.ids.remove("com.example.alpha")
        model.refreshRunningState()
        XCTAssertFalse(model.appIsRunning)
        XCTAssertFalse(model.quitDidNotFinish)
    }

    /// Trying Quit again shows the plain spinner, not the old note, and the
    /// note comes back only if this attempt also ends with the app open.
    func test_trying_quit_again_clears_the_note_while_waiting() async {
        let open = OpenApps(["com.example.alpha"])
        open.quitsWhenAsked = false
        let model = makeModel(open: open)
        await model.acceptDrop(urls: [appA])
        await model.quitApp(timeout: .milliseconds(40), pollEvery: .milliseconds(5))
        XCTAssertTrue(model.quitDidNotFinish)

        let quit = Task { await model.quitApp(timeout: .seconds(2), pollEvery: .milliseconds(5)) }
        await waitUntil { model.isQuittingApp }
        XCTAssertFalse(model.quitDidNotFinish)
        open.ids.remove("com.example.alpha")
        await quit.value

        XCTAssertFalse(model.quitDidNotFinish)
        XCTAssertEqual(open.quitRequests.count, 2)
    }

    func test_the_next_app_does_not_inherit_the_note() async {
        let open = OpenApps(["com.example.alpha", "com.example.bravo"])
        open.quitsWhenAsked = false
        let model = makeModel(open: open)
        await model.acceptDrop(urls: [appA])
        await model.quitApp(timeout: .milliseconds(40), pollEvery: .milliseconds(5))
        XCTAssertTrue(model.quitDidNotFinish)

        await model.acceptDrop(urls: [appB])
        XCTAssertTrue(model.appIsRunning, "Bravo is open too")
        XCTAssertFalse(model.quitDidNotFinish, "but nobody asked Bravo to quit")

        await model.quitApp(timeout: .milliseconds(40), pollEvery: .milliseconds(5))
        XCTAssertTrue(model.quitDidNotFinish)
        model.clear()
        XCTAssertFalse(model.quitDidNotFinish)
    }

    // MARK: - Naming what stayed open

    /// A login item has its own name, so the warning names it: the user
    /// would otherwise look for the main app, which may already be closed.
    func test_the_note_names_the_helper_that_stayed_open() async {
        let open = OpenApps(["com.example.alpha"])
        open.quitsWhenAsked = false
        open.names = ["com.example.alpha": ["Alpha Scheduler"]]
        let model = makeModel(open: open)
        await model.acceptDrop(urls: [appA])
        XCTAssertEqual(model.stillOpenNames, [], "nothing named before Quit is asked")

        await model.quitApp(timeout: .milliseconds(40), pollEvery: .milliseconds(5))

        XCTAssertTrue(model.quitDidNotFinish)
        XCTAssertEqual(model.stillOpenNames, ["Alpha Scheduler"])
    }

    /// Two open copies of the app are one thing to look for, and a blank
    /// name is no help.
    func test_names_are_listed_once_and_blanks_are_dropped() async {
        let open = OpenApps(["com.example.alpha"])
        open.quitsWhenAsked = false
        open.names = ["com.example.alpha": ["Alpha", "  ", "Alpha Scheduler", "Alpha", ""]]
        let model = makeModel(open: open)
        await model.acceptDrop(urls: [appA])

        await model.quitApp(timeout: .milliseconds(40), pollEvery: .milliseconds(5))

        XCTAssertEqual(model.stillOpenNames, ["Alpha", "Alpha Scheduler"])
    }

    /// The user answers the save question so the app quits, but its login
    /// item stays: the next look names only the helper.
    func test_refresh_names_only_what_is_still_open() async {
        let open = OpenApps(["com.example.alpha"])
        open.quitsWhenAsked = false
        open.names = ["com.example.alpha": ["Alpha", "Alpha Scheduler"]]
        let model = makeModel(open: open)
        await model.acceptDrop(urls: [appA])
        await model.quitApp(timeout: .milliseconds(40), pollEvery: .milliseconds(5))
        XCTAssertEqual(model.stillOpenNames, ["Alpha", "Alpha Scheduler"])

        open.names = ["com.example.alpha": ["Alpha Scheduler"]]
        model.refreshRunningState()
        XCTAssertTrue(model.quitDidNotFinish)
        XCTAssertEqual(model.stillOpenNames, ["Alpha Scheduler"])

        open.ids.remove("com.example.alpha")
        model.refreshRunningState()
        XCTAssertEqual(model.stillOpenNames, [])
    }

    /// Looking again without a failed Quit names nothing: the plain warning
    /// already says the app is open.
    func test_refresh_without_a_failed_quit_names_nothing() async {
        let open = OpenApps(["com.example.alpha"])
        let model = makeModel(open: open)
        await model.acceptDrop(urls: [appA])

        model.refreshRunningState()

        XCTAssertTrue(model.appIsRunning)
        XCTAssertEqual(model.stillOpenNames, [])
    }

    /// The names belong to one failed Quit of one app: trying again, a new
    /// app and clearing all drop them.
    func test_names_are_cleared_on_retry_new_app_and_clear() async {
        let open = OpenApps(["com.example.alpha", "com.example.bravo"])
        open.quitsWhenAsked = false
        open.names = ["com.example.alpha": ["Alpha Scheduler"]]
        let model = makeModel(open: open)
        await model.acceptDrop(urls: [appA])
        await model.quitApp(timeout: .milliseconds(40), pollEvery: .milliseconds(5))
        XCTAssertEqual(model.stillOpenNames, ["Alpha Scheduler"])

        let quit = Task { await model.quitApp(timeout: .seconds(2), pollEvery: .milliseconds(5)) }
        await waitUntil { model.isQuittingApp }
        XCTAssertEqual(model.stillOpenNames, [], "a new attempt is under way")
        open.ids.remove("com.example.alpha")
        await quit.value
        XCTAssertEqual(model.stillOpenNames, [], "it quit this time")

        // Opened again: look again first, as the app does on launch.
        open.ids.insert("com.example.alpha")
        model.refreshRunningState()
        await model.quitApp(timeout: .milliseconds(40), pollEvery: .milliseconds(5))
        XCTAssertEqual(model.stillOpenNames, ["Alpha Scheduler"])

        await model.acceptDrop(urls: [appB])
        XCTAssertEqual(model.stillOpenNames, [], "Bravo is open but nobody asked it to quit")

        await model.quitApp(timeout: .milliseconds(40), pollEvery: .milliseconds(5))
        XCTAssertEqual(model.stillOpenNames, ["Bravo"])
        model.clear()
        XCTAssertEqual(model.stillOpenNames, [])
    }

    func test_unique_names_keeps_first_seen_order() {
        XCTAssertEqual(UninstallerModel.uniqueNames(["B", "A", " B ", "\n", "C", "A"]), ["B", "A", "C"])
        XCTAssertEqual(UninstallerModel.uniqueNames([]), [])
    }

    // MARK: - Which open apps belong to the dropped app

    private let alpha = AppBundle(
        url: URL(fileURLWithPath: "/Applications/Alpha.app"),
        bundleIdentifier: "com.example.alpha",
        displayName: "Alpha"
    )

    private func isPart(_ id: String?, _ path: String?) -> Bool {
        UninstallerModel.isPart(of: alpha, bundleIdentifier: id, bundleURL: path.map { URL(fileURLWithPath: $0) })
    }

    func test_a_copy_of_the_app_anywhere_counts_by_its_bundle_id() {
        XCTAssertTrue(isPart("com.example.alpha", "/Applications/Alpha.app"))
        XCTAssertTrue(isPart("com.example.alpha", "/Users/test/Downloads/Alpha.app"))
        XCTAssertTrue(isPart("com.example.alpha", nil))
    }

    /// A login item keeps running after the main app quits and writes to the
    /// same files, under its own bundle ID.
    func test_a_helper_app_inside_the_bundle_counts() {
        XCTAssertTrue(isPart("com.example.alpha-scheduler",
                             "/Applications/Alpha.app/Contents/Library/LoginItems/Alpha Scheduler.app"))
        XCTAssertTrue(isPart(nil, "/Applications/Alpha.app/Contents/Frameworks/Alpha Helper.app"))
        XCTAssertTrue(isPart("com.example.alpha.helper", "/Applications/Alpha.app/Contents/Helpers/Alpha Helper.APP"))
    }

    /// The system starts and stops extensions and XPC services, so a Quit
    /// button could never clear the warning for them.
    func test_extensions_and_xpc_services_inside_the_bundle_do_not_count() {
        XCTAssertFalse(isPart("com.example.alpha.widget", "/Applications/Alpha.app/Contents/PlugIns/Widget.appex"))
        XCTAssertFalse(isPart("com.example.alpha.render", "/Applications/Alpha.app/Contents/XPCServices/Render.xpc"))
        XCTAssertFalse(isPart(nil, "/Applications/Alpha.app/Contents/Resources/alpha-helper"))
    }

    func test_other_apps_do_not_count() {
        XCTAssertFalse(isPart("com.example.bravo", "/Applications/Bravo.app"))
        XCTAssertFalse(isPart("com.example.alpha-tools", "/Applications/Alpha.app Tools.app"))
        XCTAssertFalse(isPart("com.example.alpha2", "/Applications/Alpha.app2/Contents/Library/LoginItems/Helper.app"))
        XCTAssertFalse(isPart(nil, "/Applications/Alpha.app"), "same path, no ID: it is the app, not a helper inside it")
        XCTAssertFalse(isPart(nil, nil))
    }

    /// The app can be dropped from a folder reached through a symlink (for
    /// example a linked Apps folder) while macOS reports the real path of
    /// its helper.
    func test_a_helper_counts_when_the_app_was_dropped_through_a_symlink() throws {
        let helper = appA.appending(path: "Contents/Library/LoginItems/Alpha Helper.app")
        try FileManager.default.createDirectory(at: helper, withIntermediateDirectories: true)
        let linkedFolder = tmp.appending(path: "Linked Apps")
        try FileManager.default.createSymbolicLink(at: linkedFolder, withDestinationURL: tmp)
        let dropped = AppBundle(url: linkedFolder.appending(path: "Alpha.app"),
                                bundleIdentifier: "com.example.alpha", displayName: "Alpha")
        XCTAssertTrue(UninstallerModel.isPart(of: dropped, bundleIdentifier: "com.example.alpha.helper", bundleURL: helper))
    }

    // MARK: - Apps macOS protects

    /// Drop the app and let its leftovers finish sizing.
    private func drop(_ app: URL, into model: UninstallerModel, sizing: Gate, files: URL?) async {
        let task = Task { await model.acceptDrop(urls: [app]) }
        if let files {
            await waitUntil { sizing.isWaiting(on: files) }
            sizing.release(files)
        }
        await task.value
    }

    /// Safari and the apps in /System/Applications can't be moved: the move
    /// used to be offered, ticked, and then failed. Only the leftovers go.
    func test_a_protected_app_is_left_out_and_only_its_leftovers_move() async {
        let sizing = Gate()
        var recycled: [URL] = []
        let model = makeModel(sizing: sizing,
                              recycler: { urls in recycled = urls; return (urls, nil) },
                              protection: { _ in .partOfMacOS })
        await drop(appA, into: model, sizing: sizing, files: filesA)

        XCTAssertEqual(model.appProtection, .partOfMacOS)
        XCTAssertFalse(model.includeAppItself)
        XCTAssertFalse(model.willMoveApp)
        XCTAssertEqual(model.totalSelectedBytes, 100, "the app's own size is not counted")
        XCTAssertTrue(model.hasSomethingToMove)

        await model.uninstall()
        XCTAssertEqual(recycled.map(\.path), [filesA.path])
        XCTAssertEqual(model.lastOutcome?.appLeftInstalled, false)
        XCTAssertEqual(model.phase, .done)
    }

    /// Even if the box ends up ticked, a protected app is never sent to be moved.
    func test_a_protected_app_stays_out_when_the_box_is_ticked() async {
        let sizing = Gate()
        var recycled: [URL] = []
        let model = makeModel(sizing: sizing,
                              recycler: { urls in recycled = urls; return (urls, nil) },
                              protection: { _ in .readOnlyDisk })
        await drop(appA, into: model, sizing: sizing, files: filesA)
        model.includeAppItself = true

        XCTAssertFalse(model.willMoveApp)
        XCTAssertEqual(model.totalSelectedBytes, 100)
        await model.uninstall()
        XCTAssertEqual(recycled.map(\.path), [filesA.path])
    }

    /// A protected app with nothing ticked: Uninstall has nothing to move, so
    /// it does nothing rather than report "moved 0 items".
    func test_uninstall_does_nothing_when_there_is_nothing_to_move() async throws {
        let sizing = Gate()
        let charlie = try makeApp("Charlie", id: "com.example.charlie")
        let model = makeModel(sizing: sizing, protection: { _ in .partOfMacOS })
        await drop(charlie, into: model, sizing: sizing, files: nil)

        XCTAssertEqual(model.rows.count, 0)
        XCTAssertFalse(model.hasSomethingToMove)
        await model.uninstall()
        XCTAssertEqual(model.phase, .ready)
        XCTAssertNil(model.lastOutcome)

        // The same holds for an ordinary app with the app and every leftover unticked.
        let other = makeModel(sizing: sizing)
        await drop(appA, into: other, sizing: sizing, files: filesA)
        XCTAssertTrue(other.hasSomethingToMove)
        other.includeAppItself = false
        other.setSelection(for: filesA.path, false)
        XCTAssertFalse(other.hasSomethingToMove)
        await other.uninstall()
        XCTAssertEqual(other.phase, .ready)
        XCTAssertNil(other.lastOutcome)
    }

    /// Each dropped app is checked on its own, and clearing forgets the check.
    func test_the_next_app_is_checked_again() async {
        let sizing = Gate()
        let protectedPath = appA.path
        let model = makeModel(sizing: sizing, protection: { $0.path == protectedPath ? .partOfMacOS : nil })
        await drop(appA, into: model, sizing: sizing, files: filesA)
        XCTAssertEqual(model.appProtection, .partOfMacOS)

        await drop(appB, into: model, sizing: sizing, files: filesB)
        XCTAssertNil(model.appProtection)
        XCTAssertTrue(model.includeAppItself)
        XCTAssertTrue(model.willMoveApp)

        await drop(appA, into: model, sizing: sizing, files: filesA)
        model.clear()
        XCTAssertNil(model.appProtection)
        XCTAssertTrue(model.includeAppItself)
    }

    /// Apple's IDs are never matched, so an empty list means "not looked
    /// for", not "no leftovers".
    func test_leftovers_are_not_searched_for_apples_apps() async throws {
        let sizing = Gate()
        let safari = try makeApp("Safari", id: "com.apple.Safari")
        let model = makeModel(sizing: sizing)
        XCTAssertTrue(model.leftoversWereSearched, "nothing dropped yet")
        await drop(safari, into: model, sizing: sizing, files: nil)
        XCTAssertFalse(model.leftoversWereSearched)
        await drop(appA, into: model, sizing: sizing, files: filesA)
        XCTAssertTrue(model.leftoversWereSearched)
    }

    func test_an_ordinary_app_is_not_protected() {
        XCTAssertNil(UninstallerModel.protection(of: appA))
    }

    /// Read on this Mac's own system apps.
    func test_system_apps_are_protected() throws {
        let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        guard FileManager.default.fileExists(atPath: calculator.path) else {
            throw XCTSkip("Calculator.app is not in /System/Applications on this Mac")
        }
        XCTAssertEqual(UninstallerModel.protection(of: calculator), .partOfMacOS)
    }

    /// /Applications/Safari.app is a protected link to Safari inside the system.
    func test_the_safari_link_in_applications_is_protected() throws {
        let safari = URL(fileURLWithPath: "/Applications/Safari.app")
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: safari.path)) != nil else {
            throw XCTSkip("/Applications/Safari.app is not a link on this Mac")
        }
        XCTAssertEqual(UninstallerModel.protection(of: safari), .partOfMacOS)
    }

    /// The read-only check, which covers an app inside an open disk image.
    /// Building and opening an image takes about 20 seconds, so this reads
    /// the startup disk's system volume instead: it is mounted read-only and
    /// its top folder carries no protection flag.
    func test_an_item_on_a_read_only_volume_is_protected() throws {
        let root = URL(fileURLWithPath: "/")
        var volume = statfs()
        var info = stat()
        guard statfs(root.path, &volume) == 0, volume.f_flags & UInt32(MNT_RDONLY) != 0,
              lstat(root.path, &info) == 0, info.st_flags & UInt32(SF_RESTRICTED) == 0 else {
            throw XCTSkip("/ is not a read-only, unflagged volume on this Mac")
        }
        XCTAssertEqual(UninstallerModel.protection(of: root), .readOnlyDisk)
    }
}
