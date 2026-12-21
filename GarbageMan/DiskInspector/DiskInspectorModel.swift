import Foundation
import Observation

@MainActor
@Observable
final class DiskInspectorModel {

    enum Phase: Equatable { case idle, scanning, ready }

    private(set) var phase: Phase = .idle
    private(set) var path: [URL]
    private(set) var entries: [FolderSizer.Entry] = []
    private(set) var lastScannedAt: Date?

    /// Maximum rows displayed per directory level.
    var maxRows: Int = 50

    private var inMemoryCache: [String: InspectorCache.Snapshot]
    private let persistence: InspectorCache
    private let sizer: (URL) async -> [FolderSizer.Entry]
    /// The current time. Tests pass a clock so cached scans can age.
    private let now: () -> Date

    init(root: URL = FileManager.default.homeDirectoryForCurrentUser,
         persistence: InspectorCache = InspectorCache(),
         sizer: @escaping (URL) async -> [FolderSizer.Entry] = { await FolderSizer.contents(of: $0) },
         now: @escaping () -> Date = Date.init) {
        self.path = [root]
        self.persistence = persistence
        self.sizer = sizer
        self.now = now
        self.inMemoryCache = persistence.load()
    }

    var currentRoot: URL { path.last ?? FileManager.default.homeDirectoryForCurrentUser }
    var breadcrumbs: [URL] { path }
    var canPop: Bool { path.count > 1 }
    var topEntries: [FolderSizer.Entry] { Array(entries.prefix(maxRows)) }

    /// Rows to show for the filter box, largest first, at most `maxRows`.
    /// A blank query shows `topEntries`. A query searches every child, not
    /// only the rows on screen, so a small folder in the "smaller hidden"
    /// tail can still be found by name.
    func entries(matching query: String) -> [FolderSizer.Entry] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return topEntries }
        let needle = query.lowercased()
        return Array(entries.lazy.filter { $0.displayName.lowercased().contains(needle) }.prefix(maxRows))
    }

    func reset() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        path = [home]
        entries = []
        inMemoryCache.removeAll()
        try? persistence.save(inMemoryCache)
        phase = .idle
        lastScannedAt = nil
    }

    func pop() async {
        await pop(toLevel: path.count - 2)
    }

    /// Jump straight to `breadcrumbs[level]` (0 is the starting folder).
    /// Only that folder is loaded. Going Home one level at a time used to
    /// load every folder on the way up, so one with a scan older than a day
    /// was sized again (minutes for `~/Library`) before home appeared.
    func pop(toLevel level: Int) async {
        guard level >= 0, level < path.count - 1 else { return }
        path.removeSubrange((level + 1)...)
        await loadCurrent(forceRescan: false)
    }

    func drill(into url: URL) async {
        guard url.hasDirectoryPath || (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return }
        path.append(url)
        await loadCurrent(forceRescan: false)
    }

    func scan(forceRescan: Bool = false) async {
        await loadCurrent(forceRescan: forceRescan)
    }

    private func loadCurrent(forceRescan: Bool) async {
        let root = currentRoot
        let key = root.path

        if !forceRescan,
           let cached = inMemoryCache[key],
           now().timeIntervalSince(cached.scannedAt) < 24 * 3600 {
            entries = persistence.entries(from: cached)
            phase = .ready
            lastScannedAt = cached.scannedAt
            return
        }

        // Don't wipe `entries` before the new scan finishes — the previous
        // view stays visible (dimmed by the view layer) so drilling into a
        // folder doesn't flash empty.
        phase = .scanning

        let fresh = await sizer(root)
        let scannedAt = now()
        let snapshot = persistence.snapshotAdapter(from: fresh, scannedAt: scannedAt)
        inMemoryCache[key] = snapshot
        try? persistence.save(inMemoryCache)

        // The user can go Up or Home while a slow folder is still being
        // sized. Keep the result in the cache for next time, but don't show
        // it under a different folder's breadcrumb.
        guard currentRoot == root else { return }

        entries = fresh
        lastScannedAt = scannedAt
        phase = .ready
    }
}
