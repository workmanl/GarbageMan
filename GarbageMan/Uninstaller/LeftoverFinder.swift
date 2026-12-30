import AppKit
import Foundation

/// Locates leftover files associated with an `AppBundle` across the standard
/// macOS support directories. We only ever READ here — recycling is delegated
/// to `Cleaner.recycle` after the user confirms.
enum LeftoverFinder {

    /// A discovered leftover, grouped by its parent location.
    struct Leftover: Hashable, Identifiable {
        let url: URL
        let kind: Kind
        let groupTitle: String

        var id: String { url.path }
        var displayName: String { url.lastPathComponent }

        enum Kind: String { case directory, file }
    }

    struct SearchRoot {
        let title: String
        let url: URL
        /// LaunchAgents/LaunchDaemons folders match files whose names start
        /// with the bundle identifier; for everything else we use the broader
        /// rule.
        let mode: MatchMode

        enum MatchMode {
            case standard
            case launchPlist
            /// Bundle-ID rules only, no app-name match. For folders where
            /// system services keep plain-named folders next to apps' ones.
            case bundleIDOnly
            /// Crash reports (`<process>-<date>.ips`). The file name only
            /// carries the process name, which apps can share, so a report
            /// matches by the `bundleID` in its first line instead.
            case crashReport
        }
    }

    /// The per-user cache folder macOS keeps under /var/folders (what
    /// `getconf DARWIN_USER_CACHE_DIR` prints). Apps get a folder there named
    /// by bundle ID (Metal shader caches and the like) and, unlike the temp
    /// folder beside it, nothing clears it, so it outlives the app.
    static func darwinUserCacheDirectory() -> URL? {
        let length = confstr(_CS_DARWIN_USER_CACHE_DIR, nil, 0)
        guard length > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: length)
        guard confstr(_CS_DARWIN_USER_CACHE_DIR, &buffer, length) == length else { return nil }
        let path = String(cString: buffer)
        guard !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// Standard set of roots to search, in display order.
    static func defaultRoots() -> [SearchRoot] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var roots = [
            SearchRoot(title: "User · Application Support", url: home.appending(path: "Library/Application Support"), mode: .standard),
            SearchRoot(title: "User · Caches", url: home.appending(path: "Library/Caches"), mode: .standard),
            SearchRoot(title: "User · Preferences", url: home.appending(path: "Library/Preferences"), mode: .standard),
            // Per-Mac preferences: `<bundleid>.<hardware UUID>.plist`.
            SearchRoot(title: "User · Preferences (ByHost)", url: home.appending(path: "Library/Preferences/ByHost"), mode: .standard),
            SearchRoot(title: "User · Logs", url: home.appending(path: "Library/Logs"), mode: .standard),
            SearchRoot(title: "User · Crash Reports", url: home.appending(path: "Library/Logs/DiagnosticReports"), mode: .crashReport),
            SearchRoot(title: "User · Containers", url: home.appending(path: "Library/Containers"), mode: .standard),
            SearchRoot(title: "User · Group Containers", url: home.appending(path: "Library/Group Containers"), mode: .standard),
            // Sandboxed apps and their extensions get a scripts folder named by bundle ID.
            SearchRoot(title: "User · Application Scripts", url: home.appending(path: "Library/Application Scripts"), mode: .standard),
            SearchRoot(title: "User · Saved Application State", url: home.appending(path: "Library/Saved Application State"), mode: .standard),
            SearchRoot(title: "User · WebKit", url: home.appending(path: "Library/WebKit"), mode: .standard),
            SearchRoot(title: "User · HTTPStorages", url: home.appending(path: "Library/HTTPStorages"), mode: .standard),
            SearchRoot(title: "User · Cookies", url: home.appending(path: "Library/Cookies"), mode: .standard),
            SearchRoot(title: "User · LaunchAgents", url: home.appending(path: "Library/LaunchAgents"), mode: .launchPlist),
            SearchRoot(title: "System · Application Support", url: URL(fileURLWithPath: "/Library/Application Support"), mode: .standard),
            SearchRoot(title: "System · Caches", url: URL(fileURLWithPath: "/Library/Caches"), mode: .standard),
            SearchRoot(title: "System · Logs", url: URL(fileURLWithPath: "/Library/Logs"), mode: .standard),
            SearchRoot(title: "System · Preferences", url: URL(fileURLWithPath: "/Library/Preferences"), mode: .standard),
            SearchRoot(title: "System · LaunchAgents", url: URL(fileURLWithPath: "/Library/LaunchAgents"), mode: .launchPlist),
            SearchRoot(title: "System · LaunchDaemons", url: URL(fileURLWithPath: "/Library/LaunchDaemons"), mode: .launchPlist)
        ]
        if let cache = darwinUserCacheDirectory() {
            // Shown with the other user folders, after Saved Application State.
            let index = roots.firstIndex { $0.title == "User · Saved Application State" }.map { $0 + 1 } ?? roots.endIndex
            roots.insert(SearchRoot(title: "User · Temporary Caches", url: cache, mode: .bundleIDOnly), at: index)
        }
        return roots
    }

    /// Walk every search root and collect matching leftovers for `bundle`.
    /// `isSeparateApp` says whether a longer bundle ID belongs to another
    /// installed app; its files are left out (see `belongsToAnotherApp`).
    static func find(for bundle: AppBundle,
                     roots: [SearchRoot] = defaultRoots(),
                     isSeparateApp: (String) -> Bool = LeftoverFinder.isSeparateInstalledApp) -> [Leftover] {
        var out: [Leftover] = []
        for root in roots {
            out.append(contentsOf: find(in: root, for: bundle, isSeparateApp: isSeparateApp))
        }
        return out
    }

    static func find(in root: SearchRoot,
                     for bundle: AppBundle,
                     isSeparateApp: (String) -> Bool = LeftoverFinder.isSeparateInstalledApp) -> [Leftover] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root.url.path, isDirectory: &isDir), isDir.boolValue else { return [] }
        guard let kids = try? fm.contentsOfDirectory(at: root.url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return [] }
        return kids.compactMap { child in
            let name = child.lastPathComponent
            if root.mode == .crashReport {
                guard isCrashReport(child, for: bundle),
                      let reported = crashReportBundleID(at: child),
                      !belongsToAnotherApp(reported, bundle: bundle, isSeparateApp: isSeparateApp) else { return nil }
                return Leftover(url: child, kind: .file, groupTitle: root.title)
            }
            guard matches(name: name, mode: root.mode, bundle: bundle),
                  !belongsToAnotherApp(name, bundle: bundle, isSeparateApp: isSeparateApp) else { return nil }
            let kind: Leftover.Kind
            var sub: ObjCBool = false
            if fm.fileExists(atPath: child.path, isDirectory: &sub), sub.boolValue {
                kind = .directory
            } else {
                kind = .file
            }
            return Leftover(url: child, kind: kind, groupTitle: root.title)
        }
    }

    /// The longer bundle IDs that `name` could carry under `id`, shortest
    /// first. For `com.example.app.beta.plist` under `com.example.app` these
    /// are `com.example.app.beta` and `com.example.app.beta.plist`. The ID
    /// may follow a `group.` or team-ID prefix, as in Group Containers.
    /// Empty when the name is the ID itself or doesn't start with it.
    static func nestedIDs(in name: String, under id: String) -> [String] {
        let lowerName = name.lowercased()
        let lead = id.lowercased() + "."
        var starts = [lowerName.startIndex]
        if let dot = name.firstIndex(of: "."),
           String(name[..<dot]).lowercased() == "group" || isTeamIDComponent(String(name[..<dot])) {
            starts.append(lowerName.index(after: dot))
        }
        guard let start = starts.first(where: { lowerName[$0...].hasPrefix(lead) }) else { return [] }
        let rest = name[name.index(start, offsetBy: lead.count)...]
        var out: [String] = []
        var current = id
        for part in rest.split(separator: ".", omittingEmptySubsequences: false) {
            guard !part.isEmpty else { break }
            current += "." + part
            out.append(current)
        }
        return out
    }

    /// True when `name` belongs to a different installed app whose bundle ID
    /// starts with this app's, such as Chrome Canary (`com.google.Chrome.canary`)
    /// or Chrome for Testing (`com.google.chrome.for.testing`) when removing
    /// Chrome (`com.google.Chrome`). The name matches Chrome's ID followed by
    /// ".", but the files are the other app's.
    static func belongsToAnotherApp(_ name: String, bundle: AppBundle, isSeparateApp: (String) -> Bool) -> Bool {
        nestedIDs(in: name, under: bundle.bundleIdentifier).contains(where: isSeparateApp)
    }

    /// True when macOS knows an app with bundle ID `id` that stands on its
    /// own. Helper apps inside another app's bundle don't count: Chrome's own
    /// helpers (`com.google.Chrome.helper`) live inside Chrome.app, and their
    /// files are Chrome's.
    static func isSeparateInstalledApp(_ id: String) -> Bool {
        NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id).contains { !isInsideAppBundle($0) }
    }

    /// True when `url` sits somewhere inside a `.app` bundle.
    static func isInsideAppBundle(_ url: URL) -> Bool {
        url.standardizedFileURL.deletingLastPathComponent().pathComponents.contains {
            $0.lowercased().hasSuffix(".app")
        }
    }

    /// True when `url` is a plain `.ips` crash report whose first line names
    /// `bundle`'s bundle ID, or one of its helpers (`<id>.<more>`), case
    /// ignored: the same anchored rule as the other folders. Reports for
    /// other apps and system processes, folders such as `Retired`, and files
    /// that can't be read or parsed never match.
    static func isCrashReport(_ url: URL, for bundle: AppBundle) -> Bool {
        let id = bundle.bundleIdentifier
        guard isMatchableBundleID(id), url.pathExtension.lowercased() == "ips" else { return false }
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else { return false }
        guard let reported = crashReportBundleID(at: url)?.lowercased() else { return false }
        let lowerID = id.lowercased()
        return reported == lowerID || reported.hasPrefix(lowerID + ".")
    }

    /// The `bundleID` from a crash report's one-line JSON header, read from
    /// the first 16 KB only. Nil if there is no header or no bundle ID.
    static func crashReportBundleID(at url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 16 * 1024), !head.isEmpty else { return nil }
        let line = head.split(separator: UInt8(ascii: "\n"), maxSplits: 1, omittingEmptySubsequences: false).first ?? head[...]
        guard let header = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { return nil }
        return header["bundleID"] as? String
    }

    /// Bundle IDs we refuse to match at all: Apple's own apps (system files
    /// share their prefixes) and IDs too short or generic to be safe.
    static func isMatchableBundleID(_ id: String) -> Bool {
        let lower = id.lowercased()
        guard lower.count >= 8 else { return false }
        let parts = lower.split(separator: ".", omittingEmptySubsequences: false)
        // At least vendor + org + product, so a bare vendor prefix like
        // `com.vendor` can never sweep up that vendor's other apps.
        guard parts.count >= 3, !parts.contains(where: \.isEmpty) else { return false }
        if lower == "com.apple" || lower.hasPrefix("com.apple.") || lower.contains(".com.apple.") { return false }
        // IDs that start like a container prefix are not real bundle IDs.
        if parts[0] == "group" || parts[0] == "groups" { return false }
        if isTeamIDComponent(String(id.split(separator: ".").first ?? "")) { return false }
        return true
    }

    /// Apple team IDs are exactly 10 characters of A-Z and 0-9.
    static func isTeamIDComponent(_ s: String) -> Bool {
        s.count == 10 && s.unicodeScalars.allSatisfy { ("A"..."Z").contains($0) || ("0"..."9").contains($0) }
    }

    /// Pure-function name matcher — extracted for unit testing.
    /// Every rule is anchored (exact name, or the ID followed by "."), so an
    /// app such as `com.foo.mail` never matches `com.foo.mailbox`.
    static func matches(name: String, mode: SearchRoot.MatchMode, bundle: AppBundle) -> Bool {
        let id = bundle.bundleIdentifier
        guard isMatchableBundleID(id) else { return false }
        // Crash reports are matched by their contents in `find(in:for:)`.
        if mode == .crashReport { return false }
        let lowerName = name.lowercased()
        let lowerID = id.lowercased()
        // Never offer Apple's own files, whatever app is being removed.
        if lowerName.hasPrefix("com.apple.") || lowerName.contains(".com.apple.") { return false }

        // Universal rules (apply in both modes):
        // 1. exact bundle ID match
        if lowerName == lowerID { return true }
        // 2. bundle ID prefix followed by '.', e.g. `com.example.app.helper`
        if lowerName.hasPrefix(lowerID + ".") { return true }
        // 3. Group Containers: `group.<id>` or a team-ID prefix `<TEAMID>.<id>`
        if lowerName == "group.\(lowerID)" || lowerName.hasPrefix("group.\(lowerID).") { return true }
        if let dot = name.firstIndex(of: ".") {
            // Team ID is checked on the original (case-sensitive) name.
            let prefix = String(name[..<dot])
            let rest = String(name[name.index(after: dot)...]).lowercased()
            if isTeamIDComponent(prefix) && (rest == lowerID || rest.hasPrefix(lowerID + ".")) { return true }
        }

        if mode == .launchPlist {
            // LaunchAgents/LaunchDaemons plists are usually `<bundleid>.plist`
            if lowerName == "\(lowerID).plist" { return true }
            if lowerName.hasPrefix(lowerID + ".") && lowerName.hasSuffix(".plist") { return true }
            return false
        }

        if mode == .bundleIDOnly { return false }

        // .standard mode also accepts an exact app-name match (case-insensitive)
        // — used by things like `~/Library/Caches/Slack` that don't use the bundle ID.
        // Only for names long enough to be distinctive (no "app", "kit", "tv").
        let appBase = bundle.displayName.lowercased()
        if appBase.count >= 4 {
            if lowerName == appBase { return true }
            // Pref files such as `Slack.plist`
            if lowerName == "\(appBase).plist" { return true }
        }
        return false
    }
}
