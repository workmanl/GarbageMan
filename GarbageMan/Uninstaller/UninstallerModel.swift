import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class UninstallerModel {

    enum Phase: Equatable {
        case empty
        case scanning
        case ready
        case uninstalling
        case done
    }

    struct LeftoverRow: Identifiable, Equatable {
        let leftover: LeftoverFinder.Leftover
        var size: UInt64?
        var isSelected: Bool

        var id: String { leftover.id }
    }

    struct UninstallOutcome: Equatable {
        let recycled: Int
        let failed: Int
        let bytesReclaimedEstimate: UInt64
        let errorMessage: String?
        let appWasIncluded: Bool
        let appWasRecycled: Bool

        /// True when the user asked to remove the app but it is still installed.
        var appLeftInstalled: Bool { appWasIncluded && !appWasRecycled }

        /// Build the outcome from what was attempted and what actually moved.
        /// Bytes count only the items that moved, using each item's own size,
        /// so a failed large app doesn't inflate the reclaimed total.
        static func make(
            attempted: [URL],
            succeeded: [URL],
            sizes: [URL: UInt64],
            appURL: URL?,
            error: Error?
        ) -> UninstallOutcome {
            func key(_ url: URL) -> String { url.standardizedFileURL.path }
            let moved = Set(succeeded.map(key))
            let movedAttempts = attempted.filter { moved.contains(key($0)) }
            let sizeByKey = Dictionary(sizes.map { (key($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
            let bytes = movedAttempts.reduce(UInt64(0)) { $0 &+ (sizeByKey[key($1)] ?? 0) }
            return UninstallOutcome(
                recycled: movedAttempts.count,
                failed: attempted.count - movedAttempts.count,
                bytesReclaimedEstimate: bytes,
                errorMessage: error.map { ($0 as NSError).localizedDescription },
                appWasIncluded: appURL != nil,
                appWasRecycled: appURL.map { moved.contains(key($0)) } ?? false
            )
        }
    }

    /// Why the dropped app itself can't be moved to the Trash.
    enum AppProtection: Equatable {
        /// Part of macOS. System Integrity Protection guards it, as it does
        /// Safari and the apps in /System/Applications.
        case partOfMacOS
        /// On a read-only disk, such as an open disk image.
        case readOnlyDisk
    }

    private(set) var phase: Phase = .empty
    private(set) var bundle: AppBundle?
    private(set) var rows: [LeftoverRow] = []
    private(set) var lastOutcome: UninstallOutcome?
    var includeAppItself: Bool = true
    /// Size of the dropped .app, measured once during the scan.
    private(set) var approxAppSize: UInt64 = 0
    /// Set when the dropped app can't be moved to the Trash. The app is then
    /// left out, and only its leftovers can be removed.
    private(set) var appProtection: AppProtection?
    /// True when the dropped app, or a helper app inside it, was open the
    /// last time we looked. An open
    /// app writes its settings and caches back after they are moved, so the
    /// leftovers return, and it keeps running from a bundle in the Trash.
    private(set) var appIsRunning = false
    /// True while waiting for the app to quit after asking it to.
    private(set) var isQuittingApp = false
    /// True when the user asked the app to quit and it was still open when
    /// the wait ended. It may be asking the user to save, or macOS may have
    /// reopened a login item inside it, so the warning says why it stayed.
    private(set) var quitDidNotFinish = false
    /// When the quit did not finish: the names of the app and helper apps
    /// that were still open, so the user knows which one to look for. A
    /// helper's name differs from the app's (for example "Alpha Scheduler").
    private(set) var stillOpenNames: [String] = []

    /// Goes up each time an app is dropped or cleared. A scan or uninstall
    /// that finishes under an older number belongs to an app that is no
    /// longer on screen.
    private var session = 0

    private let findLeftovers: (AppBundle) -> [LeftoverFinder.Leftover]
    private let sizer: @Sendable (URL) async -> UInt64
    private let recycler: ([URL]) async -> (succeeded: [URL], firstError: Error?)
    private let isRunning: (AppBundle) -> Bool
    private let quitter: (AppBundle) -> Void
    private let openNames: (AppBundle) -> [String]
    private let protection: (URL) -> AppProtection?

    init(findLeftovers: @escaping (AppBundle) -> [LeftoverFinder.Leftover] = { LeftoverFinder.find(for: $0) },
         sizer: @escaping @Sendable (URL) async -> UInt64 = { await CacheScanner.size(of: $0) },
         recycler: @escaping ([URL]) async -> (succeeded: [URL], firstError: Error?) = { await Cleaner.recycle($0) },
         isRunning: @escaping (AppBundle) -> Bool = UninstallerModel.isAppRunning,
         quitter: @escaping (AppBundle) -> Void = UninstallerModel.askAppToQuit,
         openNames: @escaping (AppBundle) -> [String] = UninstallerModel.openPartNames,
         protection: @escaping (URL) -> AppProtection? = UninstallerModel.protection) {
        self.findLeftovers = findLeftovers
        self.sizer = sizer
        self.recycler = recycler
        self.isRunning = isRunning
        self.quitter = quitter
        self.openNames = openNames
        self.protection = protection
    }

    /// Whether macOS stops the app at `url` from being moved to the Trash.
    /// The flag is read on the item and on what it points to, because
    /// /Applications/Safari.app is a protected link to Safari inside the
    /// system. Moving a protected app fails, so it is not offered.
    nonisolated static func protection(of url: URL) -> AppProtection? {
        let restricted = UInt32(SF_RESTRICTED)
        var info = stat()
        if lstat(url.path, &info) == 0, info.st_flags & restricted != 0 { return .partOfMacOS }
        if stat(url.path, &info) == 0, info.st_flags & restricted != 0 { return .partOfMacOS }
        var volume = statfs()
        if statfs(url.path, &volume) == 0, volume.f_flags & UInt32(MNT_RDONLY) != 0 { return .readOnlyDisk }
        return nil
    }

    /// True when Uninstall will move the app itself.
    var willMoveApp: Bool { includeAppItself && appProtection == nil }

    /// True when Uninstall has something to move: the app, or at least one
    /// ticked leftover.
    var hasSomethingToMove: Bool { willMoveApp || !selectedRows.isEmpty }

    /// False when leftovers were not looked for, because the bundle ID is
    /// Apple's (macOS keeps its own files under the same names) or too short
    /// or general to match files safely. "No leftovers" would be wrong then.
    var leftoversWereSearched: Bool {
        bundle.map { LeftoverFinder.isMatchableBundleID($0.bundleIdentifier) } ?? true
    }

    /// True when a running app is part of `app`: a copy of the app itself
    /// (same bundle ID), or a helper app shipped inside its bundle, such as a
    /// login item in Contents/Library/LoginItems. A helper often keeps
    /// running after the main app quits and writes to the same files.
    /// Extensions (.appex) and XPC services are left out: the system starts
    /// and stops those, so asking them to quit would not keep them closed.
    nonisolated static func isPart(of app: AppBundle, bundleIdentifier: String?, bundleURL: URL?) -> Bool {
        if bundleIdentifier == app.bundleIdentifier { return true }
        guard let bundleURL, bundleURL.pathExtension.lowercased() == "app" else { return false }
        func resolved(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
        let root = resolved(app.url)
        return resolved(bundleURL).hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    /// The open apps that are part of `app`.
    nonisolated static func openParts(of app: AppBundle) -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter {
            isPart(of: app, bundleIdentifier: $0.bundleIdentifier, bundleURL: $0.bundleURL)
        }
    }

    /// The names of the open apps that are part of `app`, as macOS shows
    /// them, falling back to the bundle's file name or its ID.
    nonisolated static func openPartNames(of app: AppBundle) -> [String] {
        openParts(of: app).map {
            $0.localizedName
                ?? $0.bundleURL?.deletingPathExtension().lastPathComponent
                ?? $0.bundleIdentifier
                ?? "\(app.displayName) helper"
        }
    }

    /// `names` with blanks and repeats removed, first-seen order kept. Two
    /// open copies of the same app are one name to look for.
    nonisolated static func uniqueNames(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// True when the app, or a helper app inside it, is open.
    nonisolated static func isAppRunning(_ app: AppBundle) -> Bool {
        !openParts(of: app).isEmpty
    }

    /// Asks every open copy of the app, and every helper app inside it, to
    /// quit, the same as its Quit menu item, so it can save its work or ask
    /// the user to.
    nonisolated static func askAppToQuit(_ app: AppBundle) {
        for running in openParts(of: app) {
            running.terminate()
        }
    }

    func clear() {
        session += 1
        bundle = nil
        rows = []
        phase = .empty
        lastOutcome = nil
        includeAppItself = true
        approxAppSize = 0
        appProtection = nil
        appIsRunning = false
        isQuittingApp = false
        quitDidNotFinish = false
        stillOpenNames = []
    }

    func acceptDrop(urls: [URL]) async {
        guard let url = urls.first(where: { $0.pathExtension.lowercased() == "app" }) else { return }
        guard let app = AppBundle(url: url) else { return }
        session += 1
        let mySession = session
        bundle = app
        phase = .scanning
        rows = []
        lastOutcome = nil
        appProtection = protection(app.url)
        includeAppItself = appProtection == nil
        approxAppSize = 0
        appIsRunning = false
        isQuittingApp = false
        quitDidNotFinish = false
        stillOpenNames = []

        let raw = findLeftovers(app)
        var stage: [LeftoverRow] = raw.map { LeftoverRow(leftover: $0, size: nil, isSelected: true) }

        // Size the app and its leftovers concurrently, off the main actor.
        // The app used to be walked on the main actor every time the view
        // read its size, which froze the window for seconds per click on a
        // large app such as Xcode.
        let appURL = app.url
        async let appSize = sizer(appURL)
        await withTaskGroup(of: (String, UInt64).self) { [sizer] group in
            for row in stage {
                let id = row.id
                let url = row.leftover.url
                group.addTask { (id, await sizer(url)) }
            }
            for await (id, size) in group {
                if let idx = stage.firstIndex(where: { $0.id == id }) {
                    stage[idx].size = size
                }
            }
        }
        let measuredAppSize = await appSize

        // Another app can be dropped, or this one cleared, while a large
        // folder is still being sized. Showing these rows then would offer
        // one app's files for removal under another app's name.
        guard session == mySession else { return }
        rows = stage
        approxAppSize = measuredAppSize
        appIsRunning = isRunning(app)
        phase = .ready
    }

    /// Looks again whether the app is open. It may have been opened or quit
    /// since it was dropped.
    func refreshRunningState() {
        guard let bundle else { return }
        appIsRunning = isRunning(bundle)
        if !appIsRunning { quitDidNotFinish = false }
        // The user may have quit the app by hand while a helper stays open:
        // name only what is open now.
        stillOpenNames = quitDidNotFinish ? Self.uniqueNames(openNames(bundle)) : []
    }

    /// Asks the app to quit, then waits up to `timeout` for it to close. An
    /// app with unsaved work can stay open while it asks the user, so the
    /// warning stays until it has really gone.
    func quitApp(timeout: Duration = .seconds(10), pollEvery interval: Duration = .milliseconds(100)) async {
        guard let bundle, appIsRunning, !isQuittingApp else { return }
        let mySession = session
        isQuittingApp = true
        quitDidNotFinish = false
        stillOpenNames = []
        quitter(bundle)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while isRunning(bundle), clock.now < deadline {
            try? await Task.sleep(for: interval)
            // "Choose Another" while waiting: this app is no longer on screen.
            guard session == mySession else { return }
        }
        isQuittingApp = false
        appIsRunning = isRunning(bundle)
        quitDidNotFinish = appIsRunning
        stillOpenNames = quitDidNotFinish ? Self.uniqueNames(openNames(bundle)) : []
    }

    var groupedRows: [(group: String, rows: [LeftoverRow])] {
        let groups = Dictionary(grouping: rows, by: { $0.leftover.groupTitle })
        return groups
            .sorted { $0.key < $1.key }
            .map { ($0.key, $0.value.sorted(by: { $0.leftover.displayName < $1.leftover.displayName })) }
    }

    var selectedRows: [LeftoverRow] { rows.filter { $0.isSelected } }

    var totalSelectedBytes: UInt64 {
        let leftovers: UInt64 = selectedRows.reduce(0) { acc, row in acc &+ (row.size ?? 0) }
        return willMoveApp ? leftovers &+ approxAppSize : leftovers
    }

    func setSelection(for id: String, _ value: Bool) {
        guard let idx = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[idx].isSelected = value
    }

    func uninstall() async {
        guard phase == .ready, let bundle, hasSomethingToMove else { return }
        phase = .uninstalling
        let mySession = session
        // Read before the move: clearing resets `includeAppItself`.
        let appURL = willMoveApp ? bundle.url : nil

        var urls: [URL] = []
        var sizes: [URL: UInt64] = [:]
        if let appURL {
            urls.append(appURL)
            sizes[appURL] = approxAppSize
        }
        for row in selectedRows {
            urls.append(row.leftover.url)
            sizes[row.leftover.url] = row.size ?? 0
        }

        let (succeeded, firstError) = await recycler(urls)

        lastOutcome = UninstallOutcome.make(
            attempted: urls,
            succeeded: succeeded,
            sizes: sizes,
            appURL: appURL,
            error: firstError
        )
        // The files moved either way, so the outcome is always reported. Only
        // the app still on screen is marked done.
        guard session == mySession else { return }
        phase = .done
    }
}
