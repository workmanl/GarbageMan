import XCTest

final class LeftoverFinderTests: XCTestCase {

    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "GarbageManUninstallerTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    // MARK: - Pure matcher

    func test_matches_exact_bundle_id() {
        XCTAssertTrue(LeftoverFinder.matches(name: "com.example.app", mode: .standard, bundle: bundleFixture()))
    }

    func test_matches_bundle_id_prefix_with_dot() {
        XCTAssertTrue(LeftoverFinder.matches(name: "com.example.app.helper", mode: .standard, bundle: bundleFixture()))
    }

    func test_matches_team_prefix_group_container() {
        XCTAssertTrue(LeftoverFinder.matches(name: "ABCDE12345.com.example.app", mode: .standard, bundle: bundleFixture()))
    }

    func test_matches_display_name_in_standard_mode() {
        XCTAssertTrue(LeftoverFinder.matches(name: "Example", mode: .standard, bundle: bundleFixture()))
        XCTAssertTrue(LeftoverFinder.matches(name: "example", mode: .standard, bundle: bundleFixture()))
        XCTAssertTrue(LeftoverFinder.matches(name: "Example.plist", mode: .standard, bundle: bundleFixture()))
    }

    func test_does_not_match_unrelated_name() {
        XCTAssertFalse(LeftoverFinder.matches(name: "com.other.app", mode: .standard, bundle: bundleFixture()))
        XCTAssertFalse(LeftoverFinder.matches(name: "Examplary", mode: .standard, bundle: bundleFixture()))
    }

    func test_launch_plist_mode_requires_plist_suffix() {
        XCTAssertTrue(LeftoverFinder.matches(name: "com.example.app.plist", mode: .launchPlist, bundle: bundleFixture()))
        XCTAssertTrue(LeftoverFinder.matches(name: "com.example.app.helper.plist", mode: .launchPlist, bundle: bundleFixture()))
        XCTAssertFalse(LeftoverFinder.matches(name: "Example.plist", mode: .launchPlist, bundle: bundleFixture()))
    }

    // MARK: - Filesystem search

    func test_find_in_root_picks_up_only_matching_children() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: tmp.appending(path: "com.example.app"), withIntermediateDirectories: true)
        try fm.createDirectory(at: tmp.appending(path: "com.other.app"), withIntermediateDirectories: true)
        try Data().write(to: tmp.appending(path: "Example.plist"))
        try Data().write(to: tmp.appending(path: "random.txt"))

        let root = LeftoverFinder.SearchRoot(title: "Test", url: tmp, mode: .standard)
        let hits = LeftoverFinder.find(in: root, for: bundleFixture())

        let names = Set(hits.map(\.displayName))
        XCTAssertEqual(names, ["com.example.app", "Example.plist"])
    }

    func test_find_in_root_classifies_kind() throws {
        try FileManager.default.createDirectory(at: tmp.appending(path: "com.example.app"), withIntermediateDirectories: true)
        try Data().write(to: tmp.appending(path: "com.example.app.plist"))

        let root = LeftoverFinder.SearchRoot(title: "Test", url: tmp, mode: .standard)
        let hits = LeftoverFinder.find(in: root, for: bundleFixture())
        let dirs = hits.filter { $0.kind == .directory }.map(\.displayName)
        let files = hits.filter { $0.kind == .file }.map(\.displayName)
        XCTAssertEqual(Set(dirs), ["com.example.app"])
        XCTAssertEqual(Set(files), ["com.example.app.plist"])
    }

    func test_find_returns_empty_for_missing_root() {
        let root = LeftoverFinder.SearchRoot(title: "Missing", url: tmp.appending(path: "nope"), mode: .standard)
        let hits = LeftoverFinder.find(in: root, for: bundleFixture())
        XCTAssertTrue(hits.isEmpty)
    }

    // MARK: - Search roots

    func test_default_roots_include_byhost_preferences_and_application_scripts() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let paths = Set(LeftoverFinder.defaultRoots().map(\.url.standardizedFileURL.path))
        XCTAssertTrue(paths.contains(home.appending(path: "Library/Preferences/ByHost").standardizedFileURL.path))
        XCTAssertTrue(paths.contains(home.appending(path: "Library/Application Scripts").standardizedFileURL.path))
    }

    func test_find_in_byhost_root_matches_per_mac_plists_only_for_this_app() throws {
        let uuid = "F0990D16-DEF1-5DA1-8AB0-E296219DA13D"
        try Data().write(to: tmp.appending(path: "com.example.app.\(uuid).plist"))
        try Data().write(to: tmp.appending(path: "com.example.app.helper.\(uuid).plist"))
        try Data().write(to: tmp.appending(path: "com.example.application.\(uuid).plist"))
        try Data().write(to: tmp.appending(path: "com.apple.example.app.\(uuid).plist"))

        let root = LeftoverFinder.SearchRoot(title: "User · Preferences (ByHost)", url: tmp, mode: .standard)
        let names = Set(LeftoverFinder.find(in: root, for: bundleFixture()).map(\.displayName))
        XCTAssertEqual(names, ["com.example.app.\(uuid).plist", "com.example.app.helper.\(uuid).plist"])
    }

    func test_find_in_application_scripts_root_matches_app_and_extension_folders() throws {
        let fm = FileManager.default
        for name in ["com.example.app", "com.example.app.ShareExtension", "ABCDE12345.com.example.app.shared", "com.example.appstore"] {
            try fm.createDirectory(at: tmp.appending(path: name), withIntermediateDirectories: true)
        }

        let root = LeftoverFinder.SearchRoot(title: "User · Application Scripts", url: tmp, mode: .standard)
        let hits = LeftoverFinder.find(in: root, for: bundleFixture())
        XCTAssertEqual(Set(hits.map(\.displayName)), ["com.example.app", "com.example.app.ShareExtension", "ABCDE12345.com.example.app.shared"])
        XCTAssertTrue(hits.allSatisfy { $0.kind == .directory })
    }

    // MARK: - Per-user cache folder (/var/folders/.../C)

    func test_darwin_user_cache_directory_is_the_C_folder_beside_the_temp_folder() throws {
        let cache = try XCTUnwrap(LeftoverFinder.darwinUserCacheDirectory())
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: cache.path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)
        // Outside a sandbox the temp folder is .../T and the cache folder .../C.
        let temp = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        XCTAssertEqual(cache.standardizedFileURL.path, temp.deletingLastPathComponent().appending(path: "C").standardizedFileURL.path)
    }

    func test_default_roots_include_the_user_cache_folder_matched_by_bundle_id_only() throws {
        let cache = try XCTUnwrap(LeftoverFinder.darwinUserCacheDirectory())
        let roots = LeftoverFinder.defaultRoots()
        let root = try XCTUnwrap(roots.first { $0.url.standardizedFileURL.path == cache.standardizedFileURL.path })
        XCTAssertEqual(root.title, "User · Temporary Caches")
        XCTAssertEqual(root.mode, .bundleIDOnly)
        // Listed with the user folders, before the system ones.
        let titles = roots.map(\.title)
        let index = try XCTUnwrap(titles.firstIndex(of: root.title))
        XCTAssertEqual(titles[index - 1], "User · Saved Application State")
        XCTAssertEqual(roots.count, 21)
    }

    func test_bundle_id_only_mode_never_matches_by_app_name() {
        let bundle = bundleFixture()
        XCTAssertTrue(LeftoverFinder.matches(name: "com.example.app", mode: .bundleIDOnly, bundle: bundle))
        XCTAssertTrue(LeftoverFinder.matches(name: "com.example.app.helper", mode: .bundleIDOnly, bundle: bundle))
        XCTAssertFalse(LeftoverFinder.matches(name: "Example", mode: .bundleIDOnly, bundle: bundle))
        XCTAssertFalse(LeftoverFinder.matches(name: "example.plist", mode: .bundleIDOnly, bundle: bundle))
        XCTAssertFalse(LeftoverFinder.matches(name: "com.example.appstore", mode: .bundleIDOnly, bundle: bundle))
        XCTAssertFalse(LeftoverFinder.matches(name: "com.apple.example.app", mode: .bundleIDOnly, bundle: bundle))
    }

    func test_find_in_user_cache_root_skips_service_folders_named_like_the_app() throws {
        let fm = FileManager.default
        // A tool named "Clang" must not claim the shared clang module cache.
        let clangTool = AppBundle(url: URL(fileURLWithPath: "/Applications/Clang.app"), bundleIdentifier: "com.example.clang", displayName: "clang")
        for name in ["com.example.clang", "com.example.clang.helper", "clang", "SandboxHelper", "com.apple.metal"] {
            try fm.createDirectory(at: tmp.appending(path: name), withIntermediateDirectories: true)
        }

        let root = LeftoverFinder.SearchRoot(title: "User · Temporary Caches", url: tmp, mode: .bundleIDOnly)
        let hits = LeftoverFinder.find(in: root, for: clangTool)
        XCTAssertEqual(Set(hits.map(\.displayName)), ["com.example.clang", "com.example.clang.helper"])
        XCTAssertTrue(hits.allSatisfy { $0.kind == .directory && $0.groupTitle == "User · Temporary Caches" })
    }

    // MARK: - Crash reports (~/Library/Logs/DiagnosticReports)

    func test_default_roots_include_crash_reports_matched_by_contents() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let roots = LeftoverFinder.defaultRoots()
        let root = try XCTUnwrap(roots.first { $0.title == "User · Crash Reports" })
        XCTAssertEqual(root.url.standardizedFileURL.path, home.appending(path: "Library/Logs/DiagnosticReports").standardizedFileURL.path)
        XCTAssertEqual(root.mode, .crashReport)
        let titles = roots.map(\.title)
        XCTAssertEqual(titles[try XCTUnwrap(titles.firstIndex(of: root.title)) - 1], "User · Logs")
    }

    func test_find_in_crash_reports_matches_by_bundle_id_in_the_header() throws {
        // The app's own report, a helper's, and one with the ID in other case.
        try writeCrashReport("Example-2026-12-18-173835.ips", bundleID: "com.example.app")
        try writeCrashReport("Example Helper-2026-12-18-173847.ips", bundleID: "com.example.app.helper")
        try writeCrashReport("Example-2026-12-19-090000.ips", bundleID: "COM.Example.App")
        // Another app with the same process name, an ID that only starts the
        // same, a system process, and Apple's own report.
        try writeCrashReport("Example-2026-12-20-101010.ips", bundleID: "com.other.example")
        try writeCrashReport("Example-2026-12-20-111111.ips", bundleID: "com.example.appstore")
        try writeCrashReport("ExcUserFault_exampled-2026-12-20-224236.ips", bundleID: nil)
        try writeCrashReport("Example-2026-12-20-121212.ips", bundleID: "com.apple.example.app")

        let root = LeftoverFinder.SearchRoot(title: "User · Crash Reports", url: tmp, mode: .crashReport)
        let hits = LeftoverFinder.find(in: root, for: bundleFixture())
        XCTAssertEqual(Set(hits.map(\.displayName)), ["Example-2026-12-18-173835.ips", "Example Helper-2026-12-18-173847.ips", "Example-2026-12-19-090000.ips"])
        XCTAssertTrue(hits.allSatisfy { $0.kind == .file && $0.groupTitle == "User · Crash Reports" })
    }

    func test_find_in_crash_reports_skips_folders_links_other_files_and_bad_headers() throws {
        let fm = FileManager.default
        // A matching report inside the Retired folder, and the folder itself.
        let retired = tmp.appending(path: "Retired")
        try fm.createDirectory(at: retired, withIntermediateDirectories: true)
        try writeCrashReport("Retired/Example-2026-12-01-000000.ips", bundleID: "com.example.app")
        try fm.createDirectory(at: tmp.appending(path: "com.example.app.ips"), withIntermediateDirectories: true)
        // A link to a matching report: the link is not the report.
        try fm.createSymbolicLink(at: tmp.appending(path: "Example-link.ips"), withDestinationURL: retired.appending(path: "Example-2026-12-01-000000.ips"))
        // Right header, wrong kind of file.
        try writeCrashReport("Example_2026-12-20-230155_Mac.diag", bundleID: "com.example.app")
        try writeCrashReport("com.example.app", bundleID: "com.example.app")
        // Not JSON, empty, and a header without a newline cut short.
        try Data("Process: Example\nIdentifier: com.example.app\n".utf8).write(to: tmp.appending(path: "Example-old.ips"))
        try Data().write(to: tmp.appending(path: "Example-empty.ips"))
        try Data("{\"bundleID\":\"com.example.app\"".utf8).write(to: tmp.appending(path: "Example-cut.ips"))

        let root = LeftoverFinder.SearchRoot(title: "User · Crash Reports", url: tmp, mode: .crashReport)
        XCTAssertEqual(LeftoverFinder.find(in: root, for: bundleFixture()), [])
    }

    func test_crash_reports_are_never_matched_by_name_alone() {
        XCTAssertFalse(LeftoverFinder.matches(name: "com.example.app", mode: .crashReport, bundle: bundleFixture()))
        XCTAssertFalse(LeftoverFinder.matches(name: "Example", mode: .crashReport, bundle: bundleFixture()))
    }

    func test_crash_reports_of_apple_apps_are_refused() throws {
        try writeCrashReport("Safari-2026-12-18-173835.ips", bundleID: "com.apple.Safari")
        let safari = AppBundle(url: URL(fileURLWithPath: "/Applications/Safari.app"), bundleIdentifier: "com.apple.Safari", displayName: "Safari")
        let root = LeftoverFinder.SearchRoot(title: "User · Crash Reports", url: tmp, mode: .crashReport)
        XCTAssertEqual(LeftoverFinder.find(in: root, for: safari), [])
    }

    /// Writes a report in the format macOS uses: a one-line JSON header, then
    /// the report body as more JSON.
    private func writeCrashReport(_ name: String, bundleID: String?) throws {
        var header: [String: Any] = ["app_name": "Example", "timestamp": "2026-12-18 17:38:35.00 -0800", "bug_type": "309", "name": "Example"]
        if let bundleID { header["bundleID"] = bundleID }
        var data = try JSONSerialization.data(withJSONObject: header)
        data.append(Data("\n{\n  \"procName\" : \"Example\",\n  \"bundleInfo\" : {\"CFBundleIdentifier\":\"com.example.app\"}\n}\n".utf8))
        try data.write(to: tmp.appending(path: name))
    }

    // MARK: - helpers

    // MARK: - Tightened matching (security review 2026-11-17)

    func test_does_not_match_id_as_substring() {
        // `com.example.app` must not claim `com.example.appstore` or a name that merely contains it.
        XCTAssertFalse(LeftoverFinder.matches(name: "com.example.appstore", mode: .standard, bundle: bundleFixture()))
        XCTAssertFalse(LeftoverFinder.matches(name: "backup-com.example.app-old", mode: .standard, bundle: bundleFixture()))
    }

    func test_matches_group_container_forms() {
        XCTAssertTrue(LeftoverFinder.matches(name: "group.com.example.app", mode: .standard, bundle: bundleFixture()))
        XCTAssertTrue(LeftoverFinder.matches(name: "ABCDE12345.com.example.app.shared", mode: .standard, bundle: bundleFixture()))
        XCTAssertFalse(LeftoverFinder.matches(name: "AB.com.example.app", mode: .standard, bundle: bundleFixture()))
        // Team IDs are exactly 10 uppercase letters or digits.
        XCTAssertFalse(LeftoverFinder.matches(name: "ABCD12.com.example.app", mode: .standard, bundle: bundleFixture()))
        XCTAssertFalse(LeftoverFinder.matches(name: "abcde12345.com.example.app", mode: .standard, bundle: bundleFixture()))
    }

    func test_refuses_apple_and_generic_bundle_ids() {
        let safari = AppBundle(url: URL(fileURLWithPath: "/Applications/Safari.app"), bundleIdentifier: "com.apple.Safari", displayName: "Safari")
        XCTAssertFalse(LeftoverFinder.matches(name: "com.apple.Safari", mode: .standard, bundle: safari))
        XCTAssertFalse(LeftoverFinder.matches(name: "Safari", mode: .standard, bundle: safari))

        let generic = AppBundle(url: URL(fileURLWithPath: "/Applications/X.app"), bundleIdentifier: "app", displayName: "Example")
        XCTAssertFalse(LeftoverFinder.matches(name: "app", mode: .standard, bundle: generic))
        XCTAssertFalse(LeftoverFinder.isMatchableBundleID("a.b"))
        XCTAssertFalse(LeftoverFinder.isMatchableBundleID("com..example"))
        XCTAssertTrue(LeftoverFinder.isMatchableBundleID("com.example.app"))
        // A bare vendor prefix would sweep up every app from that vendor.
        XCTAssertFalse(LeftoverFinder.isMatchableBundleID("com.vendor"))
        XCTAssertFalse(LeftoverFinder.isMatchableBundleID("com.apple"))
        XCTAssertFalse(LeftoverFinder.isMatchableBundleID("group.com.example.app"))
        XCTAssertFalse(LeftoverFinder.isMatchableBundleID("ABCDE12345.com.example.app"))
        XCTAssertFalse(LeftoverFinder.isMatchableBundleID("net.evil.com.apple.Safari"))
    }

    func test_never_offers_apple_files() {
        XCTAssertFalse(LeftoverFinder.matches(name: "com.apple.example.app", mode: .standard, bundle: bundleFixture()))
    }

    func test_short_display_names_are_not_matched() {
        let tv = AppBundle(url: URL(fileURLWithPath: "/Applications/TV.app"), bundleIdentifier: "com.example.tvapp", displayName: "TV")
        XCTAssertFalse(LeftoverFinder.matches(name: "TV", mode: .standard, bundle: tv))
        XCTAssertTrue(LeftoverFinder.matches(name: "com.example.tvapp", mode: .standard, bundle: tv))
    }

    // MARK: - Files of another app with a longer bundle ID

    func test_nested_ids_lists_longer_ids_shortest_first() {
        XCTAssertEqual(LeftoverFinder.nestedIDs(in: "com.example.app.beta.plist", under: "com.example.app"),
                       ["com.example.app.beta", "com.example.app.beta.plist"])
        // Case of the name kept, matched without case.
        XCTAssertEqual(LeftoverFinder.nestedIDs(in: "COM.Example.App.Canary", under: "com.example.app"),
                       ["com.example.app.Canary"])
        // After a group or team-ID prefix.
        XCTAssertEqual(LeftoverFinder.nestedIDs(in: "group.com.example.app.beta", under: "com.example.app"),
                       ["com.example.app.beta"])
        XCTAssertEqual(LeftoverFinder.nestedIDs(in: "ABCDE12345.com.example.app.beta", under: "com.example.app"),
                       ["com.example.app.beta"])
    }

    func test_nested_ids_is_empty_for_the_id_itself_and_other_names() {
        XCTAssertEqual(LeftoverFinder.nestedIDs(in: "com.example.app", under: "com.example.app"), [])
        XCTAssertEqual(LeftoverFinder.nestedIDs(in: "Example", under: "com.example.app"), [])
        XCTAssertEqual(LeftoverFinder.nestedIDs(in: "com.example.appstore", under: "com.example.app"), [])
        XCTAssertEqual(LeftoverFinder.nestedIDs(in: "xcom.example.app.beta", under: "com.example.app"), [])
        // Only a group or team ID may come before the app's ID.
        XCTAssertEqual(LeftoverFinder.nestedIDs(in: "other.com.example.app.beta", under: "com.example.app"), [])
    }

    func test_find_leaves_out_files_of_a_separate_app_with_a_longer_id() throws {
        let fm = FileManager.default
        // The app's own files, a helper's, and a beta build's that is installed on its own.
        for name in ["com.example.app", "com.example.app.helper", "com.example.app.beta", "group.com.example.app.beta"] {
            try fm.createDirectory(at: tmp.appending(path: name), withIntermediateDirectories: true)
        }
        try Data().write(to: tmp.appending(path: "com.example.app.plist"))
        try Data().write(to: tmp.appending(path: "com.example.app.beta.plist"))
        try Data().write(to: tmp.appending(path: "Example.plist"))

        var asked: [String] = []
        let root = LeftoverFinder.SearchRoot(title: "Test", url: tmp, mode: .standard)
        let hits = LeftoverFinder.find(in: root, for: bundleFixture()) { id in
            asked.append(id)
            return id.lowercased() == "com.example.app.beta"
        }
        XCTAssertEqual(Set(hits.map(\.displayName)),
                       ["com.example.app", "com.example.app.helper", "com.example.app.plist", "Example.plist"])
        // Names without a longer ID never ask.
        XCTAssertFalse(asked.contains { $0.lowercased() == "com.example.app" })
    }

    func test_find_keeps_everything_when_no_separate_app_owns_a_longer_id() throws {
        let fm = FileManager.default
        for name in ["com.example.app", "com.example.app.helper", "com.example.app.beta"] {
            try fm.createDirectory(at: tmp.appending(path: name), withIntermediateDirectories: true)
        }
        let root = LeftoverFinder.SearchRoot(title: "Test", url: tmp, mode: .standard)
        let hits = LeftoverFinder.find(in: root, for: bundleFixture()) { _ in false }
        XCTAssertEqual(Set(hits.map(\.displayName)), ["com.example.app", "com.example.app.helper", "com.example.app.beta"])
    }

    func test_find_in_launch_plists_leaves_out_a_separate_app_s_agent() throws {
        try Data().write(to: tmp.appending(path: "com.example.app.updater.plist"))
        try Data().write(to: tmp.appending(path: "com.example.app.beta.updater.plist"))
        let root = LeftoverFinder.SearchRoot(title: "Test", url: tmp, mode: .launchPlist)
        let hits = LeftoverFinder.find(in: root, for: bundleFixture()) { $0 == "com.example.app.beta" }
        XCTAssertEqual(hits.map(\.displayName), ["com.example.app.updater.plist"])
    }

    func test_find_in_crash_reports_leaves_out_a_separate_app_s_reports() throws {
        try writeCrashReport("Example-2026-12-18-173835.ips", bundleID: "com.example.app")
        try writeCrashReport("Example Helper-2026-12-18-173847.ips", bundleID: "com.example.app.helper")
        try writeCrashReport("Example Beta-2026-12-18-180000.ips", bundleID: "com.example.app.beta")
        let root = LeftoverFinder.SearchRoot(title: "User · Crash Reports", url: tmp, mode: .crashReport)
        let hits = LeftoverFinder.find(in: root, for: bundleFixture()) { $0 == "com.example.app.beta" }
        XCTAssertEqual(Set(hits.map(\.displayName)), ["Example-2026-12-18-173835.ips", "Example Helper-2026-12-18-173847.ips"])
    }

    func test_find_for_bundle_passes_the_owner_check_to_every_root() throws {
        let a = tmp.appending(path: "a"), b = tmp.appending(path: "b")
        for dir in [a, b] {
            try FileManager.default.createDirectory(at: dir.appending(path: "com.example.app.beta"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: dir.appending(path: "com.example.app"), withIntermediateDirectories: true)
        }
        let roots = [LeftoverFinder.SearchRoot(title: "A", url: a, mode: .standard),
                     LeftoverFinder.SearchRoot(title: "B", url: b, mode: .standard)]
        let hits = LeftoverFinder.find(for: bundleFixture(), roots: roots) { $0 == "com.example.app.beta" }
        XCTAssertEqual(hits.map(\.displayName), ["com.example.app", "com.example.app"])
    }

    func test_an_app_inside_another_app_bundle_is_not_separate() {
        XCTAssertTrue(LeftoverFinder.isInsideAppBundle(URL(fileURLWithPath: "/Applications/Example.app/Contents/Frameworks/Example Helper.app")))
        XCTAssertTrue(LeftoverFinder.isInsideAppBundle(URL(fileURLWithPath: "/Applications/Example.app/Contents/Library/LoginItems/Agent.app")))
        XCTAssertFalse(LeftoverFinder.isInsideAppBundle(URL(fileURLWithPath: "/Applications/Example Beta.app")))
        XCTAssertFalse(LeftoverFinder.isInsideAppBundle(URL(fileURLWithPath: "/Users/someone/.cache/browsers/chrome-mac/Example for Testing.app")))
    }

    func test_an_unknown_bundle_id_is_not_a_separate_app() {
        XCTAssertFalse(LeftoverFinder.isSeparateInstalledApp("com.example.app.beta.\(UUID().uuidString)"))
    }

    private func bundleFixture() -> AppBundle {
        AppBundle(
            url: URL(fileURLWithPath: "/Applications/Example.app"),
            bundleIdentifier: "com.example.app",
            displayName: "Example"
        )
    }
}
