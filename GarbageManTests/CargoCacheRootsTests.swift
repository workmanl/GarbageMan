import XCTest

final class CargoCacheRootsTests: XCTestCase {

    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appending(path: "CargoCacheRootsTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private func make(_ path: String, file: Bool = false) throws {
        let url = home.appending(path: path)
        if file {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        } else {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    private func paths(_ urls: [URL]) -> [String] {
        // Listings can return /private/var/... for a /var/... home, so match
        // on the unique folder name rather than the full prefix.
        urls.map { $0.path.components(separatedBy: home.lastPathComponent).last ?? $0.path }
    }

    /// A typical rustup-installed Cargo home.
    private func makeCargoHome() throws {
        try make(".cargo/bin/cargo", file: true)
        try make(".cargo/env", file: true)
        try make(".cargo/config.toml", file: true)
        try make(".cargo/credentials.toml", file: true)
        try make(".cargo/.crates.toml", file: true)
        try make(".cargo/registry/CACHEDIR.TAG", file: true)
        try make(".cargo/registry/cache/index.crates.io-1949cf8c6b5b557f/serde-1.0.219.crate", file: true)
        try make(".cargo/registry/src/index.crates.io-1949cf8c6b5b557f/serde-1.0.219/src/lib.rs", file: true)
        try make(".cargo/registry/index/index.crates.io-1949cf8c6b5b557f/.cache/se/rd/serde", file: true)
        try make(".cargo/git/CACHEDIR.TAG", file: true)
        try make(".cargo/git/db/ring-6f1b1c3e2a9d4b70/HEAD", file: true)
        try make(".cargo/git/checkouts/ring-6f1b1c3e2a9d4b70/a1b2c3d/Cargo.toml", file: true)
    }

    func test_roots_are_the_registry_and_git_caches() throws {
        try makeCargoHome()

        let roots = CleanCategory.cargoCacheRoots(home: home).filter {
            FileManager.default.fileExists(atPath: $0.path)
        }

        XCTAssertEqual(paths(roots), [
            "/.cargo/registry/cache",
            "/.cargo/registry/src",
            "/.cargo/registry/index",
            "/.cargo/git/db",
            "/.cargo/git/checkouts"
        ])
    }

    func test_cleaning_the_roots_leaves_binaries_config_and_credentials() throws {
        try makeCargoHome()

        let children = Cleaner.enumerableChildren(of: CleanCategory.cargoCacheRoots(home: home))

        XCTAssertEqual(paths(children), [
            "/.cargo/registry/cache/index.crates.io-1949cf8c6b5b557f",
            "/.cargo/registry/src/index.crates.io-1949cf8c6b5b557f",
            "/.cargo/registry/index/index.crates.io-1949cf8c6b5b557f",
            "/.cargo/git/db/ring-6f1b1c3e2a9d4b70",
            "/.cargo/git/checkouts/ring-6f1b1c3e2a9d4b70"
        ])
        for kept in ["bin", "env", "config.toml", "credentials.toml", ".crates.toml"] {
            XCTAssertFalse(
                children.contains { $0.lastPathComponent == kept },
                "\(kept) must never be cleaned"
            )
        }
    }

    func test_no_cargo_folder_means_nothing_to_clean() {
        let existing = CleanCategory.cargoCacheRoots(home: home).filter {
            FileManager.default.fileExists(atPath: $0.path)
        }
        XCTAssertTrue(existing.isEmpty)
    }

    func test_cargo_cache_is_a_trash_based_developer_item() {
        XCTAssertEqual(CleanCategory.cargoCache.section, .developer)
        XCTAssertNil(CleanCategory.cargoCache.customClean)
        XCTAssertFalse(CleanCategory.cargoCache.recyclesRootsDirectly)
    }
}
