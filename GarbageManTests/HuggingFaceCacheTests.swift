import XCTest

final class HuggingFaceCacheTests: XCTestCase {

    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appending(path: "HuggingFaceCacheTests-\(UUID().uuidString)")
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

    /// `HF_HOME` after `hf auth login` and downloading one model and one
    /// dataset, laid out as `huggingface_hub` (constants.py) writes it.
    private func makeHFHome() throws {
        try make(".cache/huggingface/hub/CACHEDIR.TAG")
        try make(".cache/huggingface/hub/models--org--model/blobs/9f86d081")
        try make(".cache/huggingface/hub/models--org--model/refs/main")
        try make(".cache/huggingface/hub/datasets--org--data/blobs/2c26b46b")
        try make(".cache/huggingface/hub/.locks/models--org--model/9f86d081.lock")
        try make(".cache/huggingface/xet/chunk-cache/ab/cd")
        try make(".cache/huggingface/token")
        try make(".cache/huggingface/stored_tokens")
    }

    func test_hub_and_xet_caches_are_found() throws {
        try makeHFHome()

        let existing = CleanCategory.huggingFaceCacheRoots(home: home).filter {
            FileManager.default.fileExists(atPath: $0.path)
        }
        XCTAssertEqual(paths(existing), ["/.cache/huggingface/hub", "/.cache/huggingface/xet"])
    }

    func test_cleaning_takes_only_hub_and_xet_contents() throws {
        try makeHFHome()

        let children = Cleaner.enumerableChildren(of: CleanCategory.huggingFaceCacheRoots(home: home))

        XCTAssertEqual(Set(paths(children)), [
            "/.cache/huggingface/hub/CACHEDIR.TAG",
            "/.cache/huggingface/hub/models--org--model",
            "/.cache/huggingface/hub/datasets--org--data",
            "/.cache/huggingface/xet/chunk-cache"
        ])
    }

    /// The login token lives next to the caches in `HF_HOME`; cleaning
    /// must never sign the user out.
    func test_login_tokens_are_never_cleaned() throws {
        try makeHFHome()

        let roots = CleanCategory.huggingFaceCacheRoots(home: home)
        let touched = paths(roots + Cleaner.enumerableChildren(of: roots))

        for kept in ["/.cache/huggingface", "/.cache/huggingface/token", "/.cache/huggingface/stored_tokens"] {
            XCTAssertFalse(touched.contains(kept), "\(kept) must not be cleaned")
        }
    }

    func test_no_hf_home_means_nothing_to_clean() {
        XCTAssertTrue(Cleaner.enumerableChildren(of: CleanCategory.huggingFaceCacheRoots(home: home)).isEmpty)
    }

    func test_built_in_paths_are_inside_the_default_hf_home() {
        let hfHome = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".cache/huggingface").standardizedFileURL.pathComponents
        for url in CleanCategory.huggingFaceCache.pathProvider() {
            let components = url.standardizedFileURL.pathComponents
            XCTAssertEqual(Array(components.prefix(hfHome.count)), hfHome)
            XCTAssertGreaterThan(components.count, hfHome.count, "never HF_HOME itself")
        }
    }

    func test_hugging_face_cache_is_an_unchecked_trash_based_developer_item() {
        XCTAssertTrue(CleanCategory.all.contains(CleanCategory.huggingFaceCache))
        XCTAssertEqual(CleanCategory.huggingFaceCache.section, .developer)
        XCTAssertNil(CleanCategory.huggingFaceCache.customClean)
        XCTAssertFalse(CleanCategory.huggingFaceCache.recyclesRootsDirectly)
        XCTAssertFalse(CleanCategory.huggingFaceCache.selectedByDefault)
    }

    /// Model downloads start unchecked; every other built-in row still
    /// starts checked, as before.
    @MainActor
    func test_quick_clean_starts_with_only_the_model_cache_unchecked() {
        let model = QuickCleanModel()
        let unchecked = model.rows.filter { !$0.isSelected }.map(\.id)
        XCTAssertEqual(unchecked, ["huggingface-cache"])
    }
}
