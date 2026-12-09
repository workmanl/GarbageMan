import XCTest

final class GradleCacheTests: XCTestCase {

    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appending(path: "GradleCacheTests-\(UUID().uuidString)")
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

    /// The Gradle User Home layout from Gradle's "Gradle-managed
    /// Directories" page, after a wrapper build that also used a toolchain.
    private func makeGradleHome() throws {
        try make(".gradle/caches/modules-2/files-2.1/com.squareup.okio/okio/3.9.0/abc/okio-3.9.0.jar")
        try make(".gradle/caches/8.14/kotlin-dsl/scripts/def/classes/Settings.class")
        try make(".gradle/caches/transforms-4/123/transformed/classes.jar")
        try make(".gradle/caches/journal-1/journal-1.lock")
        try make(".gradle/wrapper/dists/gradle-8.14-bin/38aieal/gradle-8.14-bin.zip")
        try make(".gradle/gradle.properties")
        try make(".gradle/init.d/repos.init.gradle.kts")
        try make(".gradle/jdks/eclipse_adoptium-21-aarch64-os_x.2/release")
        try make(".gradle/daemon/8.14/daemon-1234.out.log")
        try make(".gradle/native/abc/libnative-platform.dylib")
    }

    func test_cache_and_wrapper_dists_are_found() throws {
        try makeGradleHome()

        let existing = CleanCategory.gradleCacheRoots(home: home).filter {
            FileManager.default.fileExists(atPath: $0.path)
        }
        XCTAssertEqual(paths(existing), ["/.gradle/caches", "/.gradle/wrapper/dists"])
    }

    func test_cleaning_takes_only_cache_and_wrapper_contents() throws {
        try makeGradleHome()

        let children = Cleaner.enumerableChildren(of: CleanCategory.gradleCacheRoots(home: home))

        XCTAssertEqual(Set(paths(children)), [
            "/.gradle/caches/modules-2",
            "/.gradle/caches/8.14",
            "/.gradle/caches/transforms-4",
            "/.gradle/caches/journal-1",
            "/.gradle/wrapper/dists/gradle-8.14-bin"
        ])
    }

    /// `gradle.properties` often holds repository credentials, and `init.d`
    /// and `jdks` are setup the user made on purpose, so none may be touched.
    func test_settings_init_scripts_and_toolchain_jdks_are_never_cleaned() throws {
        try makeGradleHome()

        let roots = CleanCategory.gradleCacheRoots(home: home)
        let children = Cleaner.enumerableChildren(of: roots)
        let touched = paths(roots + children)

        for kept in ["/.gradle", "/.gradle/gradle.properties", "/.gradle/init.d", "/.gradle/jdks", "/.gradle/wrapper"] {
            XCTAssertFalse(touched.contains(kept), "\(kept) must not be cleaned")
        }
        XCTAssertFalse(touched.contains { $0.hasPrefix("/.gradle/jdks") || $0.hasPrefix("/.gradle/init.d") })
    }

    func test_no_gradle_home_means_nothing_to_clean() {
        XCTAssertTrue(Cleaner.enumerableChildren(of: CleanCategory.gradleCacheRoots(home: home)).isEmpty)
    }

    func test_built_in_paths_are_under_the_home_gradle_folder() {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.pathComponents
        for url in CleanCategory.gradleCache.pathProvider() {
            let components = url.standardizedFileURL.pathComponents
            XCTAssertEqual(Array(components.prefix(home.count + 1)), home + [".gradle"])
            XCTAssertGreaterThan(components.count, home.count + 1, "never ~/.gradle itself")
        }
    }

    func test_gradle_cache_is_a_trash_based_developer_item() {
        XCTAssertTrue(CleanCategory.all.contains(CleanCategory.gradleCache))
        XCTAssertEqual(CleanCategory.gradleCache.section, .developer)
        XCTAssertNil(CleanCategory.gradleCache.customClean)
        XCTAssertFalse(CleanCategory.gradleCache.recyclesRootsDirectly)
    }
}
