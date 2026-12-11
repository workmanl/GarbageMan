import AppKit
import XCTest

final class MavenCacheTests: XCTestCase {

    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appending(path: "MavenCacheTests-\(UUID().uuidString)")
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

    /// A `~/.m2` after builds with Maven and the Maven Wrapper, with the
    /// user's settings, encrypted master password and toolchains.
    private func makeMavenHome() throws {
        try make(".m2/repository/org/apache/commons/commons-lang3/3.17.0/commons-lang3-3.17.0.jar")
        try make(".m2/repository/com/example/my-lib/1.0-SNAPSHOT/my-lib-1.0-SNAPSHOT.jar")
        try make(".m2/repository/.locks/artifact~org.apache.commons~commons-lang3.lock")
        try make(".m2/wrapper/dists/apache-maven-3.9.11/3f2a/bin/mvn")
        try make(".m2/settings.xml")
        try make(".m2/settings-security.xml")
        try make(".m2/toolchains.xml")
    }

    func test_repository_and_wrapper_dists_are_found() throws {
        try makeMavenHome()

        let existing = CleanCategory.mavenCacheRoots(home: home).filter {
            FileManager.default.fileExists(atPath: $0.path)
        }
        XCTAssertEqual(paths(existing), ["/.m2/repository", "/.m2/wrapper/dists"])
    }

    func test_cleaning_takes_only_repository_and_wrapper_contents() throws {
        try makeMavenHome()

        let children = Cleaner.enumerableChildren(of: CleanCategory.mavenCacheRoots(home: home))

        // Hidden entries are skipped as everywhere in Quick Clean, so the
        // resolver's `.locks` folder stays for any build still running.
        XCTAssertEqual(Set(paths(children)), [
            "/.m2/repository/org",
            "/.m2/repository/com",
            "/.m2/wrapper/dists/apache-maven-3.9.11"
        ])
    }

    /// `settings.xml` holds server credentials and `settings-security.xml`
    /// the master password, so neither (nor `~/.m2` itself) may be touched.
    func test_settings_master_password_and_toolchains_are_never_cleaned() throws {
        try makeMavenHome()

        let roots = CleanCategory.mavenCacheRoots(home: home)
        let touched = paths(roots + Cleaner.enumerableChildren(of: roots))

        for kept in ["/.m2", "/.m2/settings.xml", "/.m2/settings-security.xml", "/.m2/toolchains.xml", "/.m2/wrapper"] {
            XCTAssertFalse(touched.contains(kept), "\(kept) must not be cleaned")
        }
    }

    func test_no_maven_home_means_nothing_to_clean() {
        XCTAssertTrue(Cleaner.enumerableChildren(of: CleanCategory.mavenCacheRoots(home: home)).isEmpty)
    }

    func test_built_in_paths_are_under_the_home_m2_folder() {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.pathComponents
        for url in CleanCategory.mavenCache.pathProvider() {
            let components = url.standardizedFileURL.pathComponents
            XCTAssertEqual(Array(components.prefix(home.count + 1)), home + [".m2"])
            XCTAssertGreaterThan(components.count, home.count + 1, "never ~/.m2 itself")
        }
    }

    func test_maven_cache_is_a_checked_trash_based_developer_item() {
        let maven = CleanCategory.mavenCache
        XCTAssertTrue(CleanCategory.all.contains(maven))
        XCTAssertEqual(maven.section, .developer)
        XCTAssertNil(maven.customClean)
        XCTAssertFalse(maven.recyclesRootsDirectly)
        XCTAssertTrue(maven.selectedByDefault)
        XCTAssertNotNil(NSImage(systemSymbolName: maven.symbol, accessibilityDescription: nil))
    }
}
