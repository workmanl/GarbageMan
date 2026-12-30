# GarbageMan

A small native macOS app that finds and clears the junk that quietly fills a Mac's disk: caches, logs, developer build data, old simulators and leftover app files. It lives in your menu bar and sends what it cleans to the Trash, so you can get things back.

## Features

- **Quick Clean**: sizes and clears user caches and logs, browser caches (Safari, Chrome, Firefox, Arc, Brave), Xcode DerivedData, Archives and Device Support, the Swift Package Manager cache, npm, Yarn, pnpm, Bun, Deno, pip, uv, Gem, Cargo and Gradle caches, the Go module cache, the Maven local repository, the Homebrew cache, and the Hugging Face model cache. The Yarn cache covers Yarn 1 and the global cache Yarn 2 and later use (`~/.yarn/berry/cache`); Plug'n'Play projects need a `yarn install` after it is cleaned. The Bun cache is Bun's global package cache (`~/.bun/install/cache`, or `$XDG_CACHE_HOME/.bun/install/cache`); the `bun` binary and globally installed packages are left alone, and on macOS existing projects keep working because Bun copies packages into `node_modules` with copy-on-write clones. The Deno cache is everything in `~/Library/Caches/deno` (the `DENO_DIR` that `deno info` shows) except `location_data`: downloaded remote modules and npm packages, emitted code and Deno's type-check, lint, format and V8 code caches. Deno downloads or rebuilds them on next use. `location_data` is left alone, because it holds scripts' `localStorage`, Cache API data and default Deno KV databases; `deno clean` would delete those too. A custom `DENO_DIR` location is not covered. The Gem cache is only RubyGems' spec cache and downloaded `.gem` files; installed gems and `~/.gem/credentials` are left alone. The Cargo cache is Rust's downloaded crates, unpacked sources, registry index and git dependencies in `~/.cargo/registry` and `~/.cargo/git`; Cargo fetches what a build needs again, and `cargo install` binaries, `config.toml` and `credentials.toml` are left alone. The Homebrew cache is `~/Library/Caches/Homebrew`, where Homebrew keeps downloaded bottles, installers and its formula list; it downloads them again when it needs them, and installed packages are not touched. A custom `HOMEBREW_CACHE` location is not covered. The Gradle cache is Gradle's global cache (`~/.gradle/caches`) and the Gradle versions the Wrapper downloaded (`~/.gradle/wrapper/dists`); Gradle downloads or rebuilds what a build needs again, so the next build is slower and needs the network. `gradle.properties`, `init.d` scripts and toolchain JDKs in `~/.gradle/jdks` are left alone. Stop running Gradle daemons first (`./gradlew --stop`). A custom `GRADLE_USER_HOME` location is not covered. The Maven repository is Maven's local repository (`~/.m2/repository`), which caches every downloaded dependency and plugin, and the Maven versions the Maven Wrapper downloaded (`~/.m2/wrapper/dists`). Maven downloads what a build needs again. Artifacts you `mvn install`ed but never deployed only live there, so rebuild them after cleaning. `settings.xml`, `settings-security.xml` and `toolchains.xml` are left alone. A custom `localRepository`, `maven.repo.local` or `MAVEN_USER_HOME` location is not covered. The Hugging Face cache is the models and datasets downloaded from the Hugging Face Hub (`~/.cache/huggingface/hub`) and the Xet download cache (`~/.cache/huggingface/xet`). It starts unchecked, because models are often several GB and some tools run offline from this cache; tick it to clean it, and models download again the next time they are used. Your Hugging Face login (`token`, `stored_tokens`) is left alone. Custom `HF_HOME`, `HF_HUB_CACHE` or `XDG_CACHE_HOME` locations are not covered. The Swift Package Manager cache is what `swift package purge-cache` empties in `~/Library/Caches/org.swift.swiftpm`: the git clones of package dependencies (`repositories`), cached `Package.swift` manifests (`manifests`) and registry downloads (`registry/downloads`). SwiftPM fetches them again on the next resolve, so that build is slower and needs the network. Downloaded binary targets (`artifacts`) and SwiftPM's settings in `~/Library/org.swift.swiftpm` are left alone. A custom `--cache-path` is not covered. Developer items are grouped in their own Developer section, which only appears when at least one of those tools or folders exists on the Mac. Unchecking a category keeps its folder even when it sits inside one you clean (for example, uncheck Chrome Caches and clean User Caches: Chrome's cache stays), and the Selected total leaves it out.
  - **Linked cache folders**: if you moved a cache to another drive and left a symlink in its place (for example `~/Library/Developer/Xcode/DerivedData`), its row shows the size of the real folder and cleans what is inside it. The link and the folder stay, and files go to that drive's own Trash. Cleaning User Caches leaves the link of a cache that has its own row in place, even while the drive is disconnected (except Deno's, whose row lists what is inside the folder). A link to a whole drive, or to a folder that contains your home folder, is not followed. The uv and Go rows don't follow a linked cache folder.
  - **Unavailable Simulators**: removes simulator devices whose runtime is no longer installed, using Apple's own `xcrun simctl delete unavailable`.
  - **uv Cache**: `~/.cache/uv`, cleaned with uv's own `uv cache clean` because uv says its cache must never be edited by hand. Packages download again the next time they're needed, and existing virtual environments keep working.
  - **Go Module Cache**: `~/go/pkg/mod`, cleaned with Go's own `go clean -modcache`, because Go makes the cache read-only and a plain delete fails. Go downloads the modules a build needs again, so the next build is slower and needs the network. Tools installed with `go install` (`~/go/bin`) are left alone. Go is looked for in `/usr/local/go/bin`, `/opt/homebrew/bin` and `/usr/local/bin`. A custom `GOPATH` or `GOMODCACHE` location is not covered.
  - **Old Temp Build Folders**: your own folders in `/private/tmp` where nothing, at any depth, has changed for 2+ days (old build and test output). A folder you unpacked recently counts as changed even if the files inside keep old dates, and a folder that can't be read completely is left alone. Folders belonging to running tools and the system are skipped.
- **Uninstaller**: drag in an app to find its leftover files (preferences, including per-Mac ByHost preferences, caches, including the per-user cache folder macOS keeps under /var/folders, containers, Application Scripts folders, launch agents, and its crash reports in `~/Library/Logs/DiagnosticReports`, picked by the bundle ID written inside each report) and remove them together. Files that belong to another installed app whose bundle ID starts with the same one, such as Chrome Canary or Chrome for Testing when you remove Chrome, are left alone. If the app is still open, or a helper app inside it is (such as a login item that keeps running after the app quits), it warns you and offers to quit them first, because an open app writes its settings and caches back after they are moved. If something is still open after it asks, it names what stayed open (often a helper with its own name, such as a scheduler or menu bar item) and says why that can happen: the app may be waiting for you to save, or macOS may reopen a login item until you turn it off.
- **Disk Inspector**: browse folder sizes to see where your space went. Sizes include the hidden files inside each folder, such as `.git` and `node_modules/.pnpm`.
- **Menu bar monitor**: disk, memory (counted like Activity Monitor's Memory Used, so cached files don't count), CPU and battery at a glance. Its menu opens Quick Clean, Uninstaller or Disk Inspector directly, and brings the main window back if you closed it.

Empty Trash leaves locked items (Finder's Get Info > Locked) in the Trash and says how many, so you can unlock them and empty again.

Everything except Empty Trash, simulator deletion, the uv cache and the Go module cache goes to the Trash, never a permanent delete. The Clean confirmation names any selected item that can't be restored.

## Requirements

- macOS 14 or later
- Xcode 16+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen) to build

## Build

```bash
xcodegen generate
xcodebuild -project GarbageMan.xcodeproj -scheme GarbageMan -configuration Debug -derivedDataPath build build
open build/Build/Products/Debug/GarbageMan.app
```

Run the tests:

```bash
xcodebuild -project GarbageMan.xcodeproj -scheme GarbageMan -derivedDataPath build test
```

`scripts/make-dmg.sh` builds a Release DMG.

## License

MIT. See [LICENSE](LICENSE).
