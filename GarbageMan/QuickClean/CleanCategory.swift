import Foundation

/// Result of a category that cleans itself with a command instead of the
/// default recycle-to-Trash flow (for example `xcrun simctl delete unavailable`).
struct CustomCleanOutcome: Equatable {
    var succeeded: Int
    var failed: Int
    /// Bytes of the items that were actually removed, measured by the
    /// cleaner itself (not a share of the row's last scanned size).
    var bytesReclaimed: UInt64 = 0
    var errorMessage: String?
}

/// A category of reclaimable disk space. Each category resolves to one or more
/// concrete paths at runtime.
struct CleanCategory: Identifiable, Hashable {

    /// Where the category is listed in Quick Clean. Developer categories are
    /// only shown when at least one of them exists on this Mac.
    enum Section: String, CaseIterable {
        case general
        case developer

        var title: String {
            switch self {
            case .general: "General"
            case .developer: "Developer"
            }
        }
    }

    let id: String
    let title: String
    let subtitle: String
    let symbol: String
    let section: Section
    /// When `true` the resolved paths themselves are recycled (each one is a
    /// disposable folder, like a stale build dir in /private/tmp). When
    /// `false` (default) only the CHILDREN of each root are recycled so dirs
    /// like `~/Library/Caches` keep existing.
    let recyclesRootsDirectly: Bool
    /// Whether the row starts checked. `false` for items that are slow or
    /// costly to get back (multi-GB model downloads), so they are only
    /// cleaned when the user ticks them.
    let selectedByDefault: Bool
    /// Optional command-based cleaner. When set, Quick Clean calls this
    /// instead of recycling paths; the paths are still used for sizing.
    let customClean: (() async -> CustomCleanOutcome)?
    /// Optional check that is too slow for `pathProvider`, which runs on the
    /// main actor. Paths it rejects are not sized, shown or cleaned.
    let verifyPath: (@Sendable (URL) -> Bool)?
    /// Paths produced lazily so we can reference $HOME and other dynamic
    /// locations without baking them into static initialisers.
    let pathProvider: () -> [URL]

    init(
        id: String,
        title: String,
        subtitle: String,
        symbol: String,
        section: Section = .general,
        recyclesRootsDirectly: Bool = false,
        selectedByDefault: Bool = true,
        customClean: (() async -> CustomCleanOutcome)? = nil,
        verifyPath: (@Sendable (URL) -> Bool)? = nil,
        pathProvider: @escaping () -> [URL]
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.section = section
        self.recyclesRootsDirectly = recyclesRootsDirectly
        self.selectedByDefault = selectedByDefault
        self.customClean = customClean
        self.verifyPath = verifyPath
        self.pathProvider = pathProvider
    }

    /// Whether a root that is a symlink is sized and cleaned through the
    /// link. Not for rows that recycle the paths themselves (only the link
    /// would move) or that hand the folder to another tool.
    var followsLinkedRoots: Bool { !recyclesRootsDirectly && customClean == nil }

    func resolvedPaths() -> [URL] {
        pathProvider().filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// `resolvedPaths()` that also pass `verifyPath`, checked off the main
    /// actor.
    func verifiedPaths() async -> [URL] {
        let paths = resolvedPaths()
        guard let verifyPath else { return paths }
        return await Task.detached(priority: .userInitiated) { paths.filter(verifyPath) }.value
    }

    static func == (lhs: CleanCategory, rhs: CleanCategory) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

extension CleanCategory {

    static let all: [CleanCategory] = [
        userCaches,
        userLogs,
        trash,
        safariCaches,
        chromeCaches,
        firefoxCaches,
        arcCaches,
        braveCaches,
        xcodeDerivedData,
        xcodeArchives,
        xcodeDeviceSupport,
        swiftPMCache,
        unavailableSimulators,
        staleTempFolders,
        npmCache,
        yarnCache,
        pnpmStore,
        bunCache,
        denoCache,
        pipCache,
        uvCache,
        gemCache,
        cargoCache,
        goModCache,
        homebrewCache,
        gradleCache,
        mavenCache,
        huggingFaceCache
    ]

    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    static let userCaches = CleanCategory(
        id: "user-caches",
        title: "User Caches",
        subtitle: "~/Library/Caches",
        symbol: "doc.zipper"
    ) { [home.appending(path: "Library/Caches")] }

    static let userLogs = CleanCategory(
        id: "user-logs",
        title: "User Logs",
        subtitle: "~/Library/Logs",
        symbol: "doc.text.magnifyingglass"
    ) { [home.appending(path: "Library/Logs")] }

    static let trash = CleanCategory(
        id: "trash",
        title: "Trash",
        subtitle: "~/.Trash",
        symbol: "trash"
    ) { [home.appending(path: ".Trash")] }

    static let safariCaches = CleanCategory(
        id: "safari-caches",
        title: "Safari Caches",
        subtitle: "~/Library/Caches/com.apple.Safari",
        symbol: "safari"
    ) {
        [
            home.appending(path: "Library/Caches/com.apple.Safari"),
            home.appending(path: "Library/Caches/com.apple.WebKit.WebContent")
        ]
    }

    static let chromeCaches = CleanCategory(
        id: "chrome-caches",
        title: "Chrome Caches",
        subtitle: "~/Library/Caches/Google/Chrome",
        symbol: "globe"
    ) {
        [
            home.appending(path: "Library/Caches/Google/Chrome"),
            home.appending(path: "Library/Application Support/Google/Chrome/Default/Cache")
        ]
    }

    static let firefoxCaches = CleanCategory(
        id: "firefox-caches",
        title: "Firefox Caches",
        subtitle: "~/Library/Caches/Firefox",
        symbol: "globe.americas"
    ) { [home.appending(path: "Library/Caches/Firefox")] }

    static let arcCaches = CleanCategory(
        id: "arc-caches",
        title: "Arc Caches",
        subtitle: "~/Library/Caches/Arc",
        symbol: "arrow.up.right.circle"
    ) {
        [
            home.appending(path: "Library/Caches/Arc"),
            home.appending(path: "Library/Caches/company.thebrowser.Browser")
        ]
    }

    static let braveCaches = CleanCategory(
        id: "brave-caches",
        title: "Brave Caches",
        subtitle: "~/Library/Caches/BraveSoftware",
        symbol: "shield"
    ) { [home.appending(path: "Library/Caches/BraveSoftware")] }

    static let xcodeDerivedData = CleanCategory(
        id: "xcode-derived",
        title: "Xcode DerivedData",
        subtitle: "~/Library/Developer/Xcode/DerivedData",
        symbol: "hammer",
        section: .developer
    ) { [home.appending(path: "Library/Developer/Xcode/DerivedData")] }

    static let xcodeArchives = CleanCategory(
        id: "xcode-archives",
        title: "Xcode Archives",
        subtitle: "~/Library/Developer/Xcode/Archives",
        symbol: "archivebox",
        section: .developer
    ) { [home.appending(path: "Library/Developer/Xcode/Archives")] }

    static let xcodeDeviceSupport = CleanCategory(
        id: "xcode-device-support",
        title: "Xcode Device Support",
        subtitle: "~/Library/Developer/Xcode/iOS DeviceSupport",
        symbol: "iphone",
        section: .developer
    ) {
        [
            home.appending(path: "Library/Developer/Xcode/iOS DeviceSupport"),
            home.appending(path: "Library/Developer/Xcode/watchOS DeviceSupport"),
            home.appending(path: "Library/Developer/Xcode/tvOS DeviceSupport"),
            home.appending(path: "Library/Developer/Xcode/visionOS DeviceSupport"),
            home.appending(path: "Library/Developer/Xcode/macOS DeviceSupport")
        ]
    }

    static let swiftPMCache = CleanCategory(
        id: "swiftpm-cache",
        title: "Swift Package Cache",
        subtitle: "~/Library/Caches/org.swift.swiftpm",
        symbol: "shippingbox",
        section: .developer
    ) { swiftPMCacheRoots(home: home) }

    /// Swift Package Manager's shared cache: bare git clones of every
    /// package dependency (`repositories`),
    /// parsed `Package.swift` manifests (`manifests`) and source archives
    /// from package registries (`registry/downloads`). These are exactly the
    /// folders `swift package purge-cache` ("Purge the global repository
    /// cache") empties; SwiftPM fetches what a build needs again. The rest of
    /// the folder is left alone, as purge-cache leaves it: downloaded binary
    /// targets (`artifacts`) and the package collections index. SwiftPM's
    /// configuration and fingerprints live in `~/Library/org.swift.swiftpm`,
    /// outside Caches, and are never touched. A custom `--cache-path` is not
    /// followed.
    static func swiftPMCacheRoots(home: URL) -> [URL] {
        let cache = home.appending(path: "Library/Caches/org.swift.swiftpm")
        return [
            cache.appending(path: "repositories"),
            cache.appending(path: "manifests"),
            cache.appending(path: "registry/downloads")
        ]
    }

    /// Simulator devices whose runtime is no longer installed. Sized from
    /// their device folders; cleaned with `xcrun simctl delete unavailable`
    /// so CoreSimulator's own device set stays consistent.
    static let unavailableSimulators = CleanCategory(
        id: "unavailable-simulators",
        title: "Unavailable Simulators",
        subtitle: "xcrun simctl delete unavailable",
        symbol: "iphone.slash",
        section: .developer,
        customClean: { await SimulatorCleaner.deleteUnavailable() }
    ) { SimulatorCleaner.unavailableDeviceDirectories() }

    /// Your own folders in /private/tmp that nothing has touched for 2+ days
    /// (old build and test output). Whole folders go to the Trash.
    static let staleTempFolders = CleanCategory(
        id: "stale-temp-folders",
        title: "Old Temp Build Folders",
        subtitle: "/private/tmp folders untouched for 2+ days",
        symbol: "folder.badge.minus",
        section: .developer,
        recyclesRootsDirectly: true,
        verifyPath: { TempFolderFinder.isUntouched($0) }
    ) { TempFolderFinder.staleFolders() }

    static let npmCache = CleanCategory(
        id: "npm-cache",
        title: "npm Cache",
        subtitle: "~/.npm",
        symbol: "shippingbox",
        section: .developer
    ) { [home.appending(path: ".npm")] }

    static let yarnCache = CleanCategory(
        id: "yarn-cache",
        title: "Yarn Cache",
        subtitle: "~/Library/Caches/Yarn, ~/.yarn/berry/cache",
        symbol: "shippingbox.fill",
        section: .developer
    ) { yarnCacheRoots(home: home) }

    /// Yarn 1's cache plus the global cache Yarn 2+ uses by default
    /// (`enableGlobalCache`, stored in `<globalFolder>/cache`, where
    /// `globalFolder` is `~/.yarn/berry`, or `$XDG_DATA_HOME/yarn/berry`).
    /// `~/.yarn/cache` is not one of them: that name is only a project's
    /// local cache. Plug'n'Play projects read packages from the global
    /// cache, so they need a `yarn install` after it is cleaned.
    static func yarnCacheRoots(home: URL) -> [URL] {
        [
            home.appending(path: "Library/Caches/Yarn"),
            home.appending(path: ".yarn/berry/cache"),
            home.appending(path: ".local/share/yarn/berry/cache")
        ]
    }

    static let pnpmStore = CleanCategory(
        id: "pnpm-store",
        title: "pnpm Store",
        subtitle: "~/Library/pnpm/store",
        symbol: "cube.box",
        section: .developer
    ) {
        [
            home.appending(path: "Library/pnpm/store"),
            home.appending(path: ".pnpm-store")
        ]
    }

    static let bunCache = CleanCategory(
        id: "bun-cache",
        title: "Bun Cache",
        subtitle: "~/.bun/install/cache",
        symbol: "takeoutbag.and.cup.and.straw",
        section: .developer
    ) { bunCacheRoots(home: home) }

    /// Bun's global package cache. Bun uses `$XDG_CACHE_HOME/.bun/install/cache`
    /// when `XDG_CACHE_HOME` is set (commonly `~/.cache`), otherwise
    /// `~/.bun/install/cache`. Never `~/.bun` itself: it also holds the `bun`
    /// binary (`bin`) and globally installed packages (`install/global`).
    /// On macOS Bun installs packages into `node_modules` with `clonefile`,
    /// so existing projects keep their own copies.
    static func bunCacheRoots(home: URL) -> [URL] {
        [
            home.appending(path: ".bun/install/cache"),
            home.appending(path: ".cache/.bun/install/cache")
        ]
    }

    static let denoCache = CleanCategory(
        id: "deno-cache",
        title: "Deno Cache",
        subtitle: "~/Library/Caches/deno (keeps location_data)",
        symbol: "lizard",
        section: .developer,
        recyclesRootsDirectly: true
    ) { denoCacheItems(home: home) }

    /// Everything in Deno's cache folder (`DENO_DIR`, which `deno info`
    /// reports as `~/Library/Caches/deno` on macOS) except `location_data`:
    /// remote modules (`remote`, `deps` before Deno 2), npm packages (`npm`),
    /// emitted code (`gen`), language server registries (`registries`) and
    /// the SQLite caches for type checking, linting, formatting and V8 code.
    /// Deno downloads or rebuilds them on next use. `deno clean` would also
    /// remove `location_data`, but that is "Origin storage": the
    /// `localStorage`, Cache API data and default Deno KV databases of
    /// scripts, so it is kept. Each item is moved whole; Deno recreates the
    /// folder's contents. A custom `DENO_DIR` is not followed.
    static func denoCacheItems(home: URL) -> [URL] {
        let denoDir = home.appending(path: "Library/Caches/deno")
        return Cleaner.contents(ofRoot: denoDir)
            .filter { $0.lastPathComponent != "location_data" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static let pipCache = CleanCategory(
        id: "pip-cache",
        title: "pip Cache",
        subtitle: "~/Library/Caches/pip",
        symbol: "ladybug",
        section: .developer
    ) { [home.appending(path: "Library/Caches/pip")] }

    /// uv's cache. Cleaned with `uv cache clean`, because uv's docs say the
    /// cache must never be changed by removing files directly.
    static let uvCache = CleanCategory(
        id: "uv-cache",
        title: "uv Cache",
        subtitle: "~/.cache/uv (uv cache clean)",
        symbol: "bolt",
        section: .developer,
        customClean: { await UvCacheCleaner.clean() }
    ) { UvCacheCleaner.cacheRoots(home: home) }

    /// Only RubyGems' caches, never `~/.gem` itself: that folder also holds
    /// gems installed with `--user-install` and the RubyGems API key
    /// (`~/.gem/credentials`).
    static let gemCache = CleanCategory(
        id: "gem-cache",
        title: "Gem Cache",
        subtitle: "~/.gem/specs, ~/.gem/ruby/*/cache",
        symbol: "diamond",
        section: .developer
    ) { gemCacheRoots(home: home) }

    /// RubyGems' spec cache plus the downloaded `.gem` files in each user gem
    /// directory, for both the classic `~/.gem` layout and the XDG one
    /// (`~/.cache/gem`, `~/.local/share/gem`).
    static func gemCacheRoots(home: URL) -> [URL] {
        var roots = [
            home.appending(path: ".gem/specs"),
            home.appending(path: ".cache/gem/specs")
        ]
        for gemHome in [".gem/ruby", ".local/share/gem/ruby"] {
            let versions = (try? FileManager.default.contentsOfDirectory(
                at: home.appending(path: gemHome),
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )) ?? []
            roots += versions
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
                .map { $0.appending(path: "cache") }
        }
        return roots
    }

    static let cargoCache = CleanCategory(
        id: "cargo-cache",
        title: "Cargo Cache",
        subtitle: "~/.cargo/registry, ~/.cargo/git",
        symbol: "gearshape.2",
        section: .developer
    ) { cargoCacheRoots(home: home) }

    /// Rust's downloaded crates (`registry/cache`), their unpacked sources
    /// (`registry/src`), the registry index, and git dependencies
    /// (`git/db`, `git/checkouts`). The Cargo book says any of these can be
    /// removed and Cargo restores what a build needs. Never `~/.cargo`
    /// itself: it also holds `cargo install` binaries (`bin`), `config.toml`
    /// and the registry login in `credentials.toml`.
    static func cargoCacheRoots(home: URL) -> [URL] {
        [
            "registry/cache",
            "registry/src",
            "registry/index",
            "git/db",
            "git/checkouts"
        ].map { home.appending(path: ".cargo/\($0)") }
    }

    /// Go's module cache (`~/go/pkg/mod`). Cleaned with `go clean -modcache`
    /// because Go makes the cache read-only.
    static let goModCache = CleanCategory(
        id: "go-mod-cache",
        title: "Go Module Cache",
        subtitle: "~/go/pkg/mod (go clean -modcache)",
        symbol: "square.stack.3d.up",
        section: .developer,
        customClean: { await GoModCacheCleaner.clean() }
    ) { GoModCacheCleaner.cacheRoots(home: home) }

    static let homebrewCache = CleanCategory(
        id: "homebrew-cache",
        title: "Homebrew Cache",
        subtitle: "~/Library/Caches/Homebrew",
        symbol: "mug",
        section: .developer
    ) { homebrewCacheRoots(home: home) }

    /// Homebrew's download cache (`brew --cache`): bottles, source tarballs,
    /// cask installers and its formula/cask API files. On macOS it defaults
    /// to `~/Library/Caches/Homebrew` (Homebrew's `utils/os.sh`), and
    /// `brew cleanup --help` says to `rm -rf "$(brew --cache)"` to delete
    /// even the downloads of installed packages. Installed formulae live in
    /// the Homebrew prefix (`/opt/homebrew/Cellar`), not here. A custom
    /// `HOMEBREW_CACHE` is not followed.
    static func homebrewCacheRoots(home: URL) -> [URL] {
        [home.appending(path: "Library/Caches/Homebrew")]
    }

    static let gradleCache = CleanCategory(
        id: "gradle-cache",
        title: "Gradle Cache",
        subtitle: "~/.gradle/caches, ~/.gradle/wrapper/dists",
        symbol: "tray.2",
        section: .developer
    ) { gradleCacheRoots(home: home) }

    /// Gradle's global cache (`caches`: downloaded dependencies, compiled
    /// build scripts, transforms) and the Gradle versions the Wrapper
    /// downloaded (`wrapper/dists`). Gradle's "Gradle-managed Directories"
    /// page says files in these are either recreated locally or downloaded
    /// again, and Gradle prunes both on its own after 7 or 30 days. Never
    /// `~/.gradle` itself: it also holds `gradle.properties` (often with
    /// repository credentials), `init.d` scripts and toolchain JDKs (`jdks`).
    /// A custom `GRADLE_USER_HOME` is not followed.
    static func gradleCacheRoots(home: URL) -> [URL] {
        [
            home.appending(path: ".gradle/caches"),
            home.appending(path: ".gradle/wrapper/dists")
        ]
    }

    static let mavenCache = CleanCategory(
        id: "maven-cache",
        title: "Maven Repository",
        subtitle: "~/.m2/repository, ~/.m2/wrapper/dists",
        symbol: "books.vertical",
        section: .developer
    ) { mavenCacheRoots(home: home) }

    /// Maven's local repository (`repository`) and the Maven versions the
    /// Maven Wrapper downloaded (`wrapper/dists`). Maven's "Introduction to
    /// Repositories" guide says the local repository caches remote downloads
    /// and can be cleaned out when disk space is short; Maven downloads what
    /// a build needs again. Artifacts you `mvn install`ed but never deployed
    /// only live there, so rebuild them afterwards. Never `~/.m2` itself: it
    /// also holds `settings.xml` (server credentials),
    /// `settings-security.xml` (the master password) and `toolchains.xml`.
    /// A custom `localRepository`, `maven.repo.local` or `MAVEN_USER_HOME`
    /// is not followed.
    static func mavenCacheRoots(home: URL) -> [URL] {
        [
            home.appending(path: ".m2/repository"),
            home.appending(path: ".m2/wrapper/dists")
        ]
    }

    static let huggingFaceCache = CleanCategory(
        id: "huggingface-cache",
        title: "Hugging Face Cache",
        subtitle: "~/.cache/huggingface/hub, ~/.cache/huggingface/xet",
        symbol: "cpu",
        section: .developer,
        selectedByDefault: false
    ) { huggingFaceCacheRoots(home: home) }

    /// Models and datasets downloaded from the Hugging Face Hub (`hub`) and
    /// the Xet chunk cache used to download them (`xet`). Both sit in
    /// `HF_HOME`, which `huggingface_hub` (constants.py) defaults to
    /// `~/.cache/huggingface`, and are downloaded again on next use. Never
    /// `HF_HOME` itself: it also holds the login token (`token`) and other
    /// saved tokens (`stored_tokens`). Unchecked by default because models
    /// are often several GB and some tools run offline from this cache.
    /// Custom `HF_HOME`, `HF_HUB_CACHE` and `XDG_CACHE_HOME` locations are
    /// not followed.
    static func huggingFaceCacheRoots(home: URL) -> [URL] {
        [
            home.appending(path: ".cache/huggingface/hub"),
            home.appending(path: ".cache/huggingface/xet")
        ]
    }
}
