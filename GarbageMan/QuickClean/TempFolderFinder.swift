import Foundation

/// Finds disposable folders in /private/tmp: folders you own that nothing has
/// written to for a while (old build output, test browser profiles, render
/// scratch). Only direct children of the root are considered.
///
/// Safety rules:
/// - Only directories (never sockets, files or symlinks).
/// - Only folders owned by the current user.
/// - Never names on the protected list (live tool temp dirs, system dirs).
/// - "Untouched" means nothing in the folder, at any depth, is newer than
///   `olderThan`. `staleFolders` only looks at the folder and its direct
///   children, which is cheap enough for the main actor. `isUntouched` walks
///   the rest; Quick Clean runs it off the main actor before it sizes a
///   folder and again right before it moves one.
enum TempFolderFinder {

    static let defaultRoot = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
    static let defaultAge: TimeInterval = 2 * 24 * 60 * 60

    /// Prefixes of folders that belong to running tools or the system.
    static let protectedPrefixes = [
        ".", "claude-", "codex-", "com.apple", "com.openai", "launchd", "powerlog", "tmux-", "ssh-", "KSOutOfProcessFetcher", "boost_interprocess"
    ]

    static func staleFolders(
        root: URL = defaultRoot,
        olderThan age: TimeInterval = defaultAge,
        now: Date = .now,
        ownerUID: uid_t = getuid()
    ) -> [URL] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let children = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: keys,
            options: []
        ) else { return [] }

        let cutoff = now.addingTimeInterval(-age)
        return children.filter { url in
            let name = url.lastPathComponent
            if protectedPrefixes.contains(where: { name.hasPrefix($0) }) { return false }
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isDirectory == true,
                  values.isSymbolicLink != true else { return false }
            guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                  let owner = (attrs[.ownerAccountID] as? NSNumber)?.uint32Value,
                  owner == ownerUID else { return false }
            return newestModification(of: url) < cutoff
        }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// `true` when nothing in `folder`, at any depth, changed within `age`.
    ///
    /// A build that rewrites files a few levels down leaves the dates of the
    /// folders above them alone, so the top levels can't show it is running.
    /// Status-change dates (ctime) count too: unpacking an archive restores
    /// the old modification dates, so a folder extracted a minute ago would
    /// otherwise look years old. Symlinks and other volumes are not followed.
    /// A folder that can't be read completely is reported as touched.
    static func isUntouched(
        _ folder: URL,
        for age: TimeInterval = defaultAge,
        now: Date = .now
    ) -> Bool {
        let cutoff = now.addingTimeInterval(-age).timeIntervalSince1970
        guard let path = folder.withUnsafeFileSystemRepresentation({ $0.flatMap { strdup($0) } }) else { return false }
        defer { free(path) }
        var arguments: [UnsafeMutablePointer<CChar>?] = [path, nil]
        // fts reads dates several times faster than FileManager's enumerator.
        guard let walk = fts_open(&arguments, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return false }
        defer { fts_close(walk) }

        func seconds(_ time: timespec) -> TimeInterval {
            TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1_000_000_000
        }

        errno = 0
        while let entry = fts_read(walk) {
            switch Int32(entry.pointee.fts_info) {
            case FTS_DP:
                continue // Second visit of a folder, after its contents.
            case FTS_DNR, FTS_ERR, FTS_NS:
                return false
            default:
                guard let info = entry.pointee.fts_statp?.pointee else { return false }
                if max(seconds(info.st_mtimespec), seconds(info.st_ctimespec)) >= cutoff { return false }
            }
            errno = 0
        }
        // fts_read returns nil both at the end (errno 0) and on an error.
        return errno == 0
    }

    /// Newest modification date of a folder and its direct children.
    static func newestModification(of url: URL) -> Date {
        let fm = FileManager.default
        var newest = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        if let kids = try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: []
        ) {
            for kid in kids {
                if let date = (try? kid.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                   date > newest {
                    newest = date
                }
            }
        }
        return newest
    }
}
