import AppKit
import Foundation

/// Moves the contents of a directory into the system Trash.
///
/// Two important invariants:
/// 1. We recycle the CHILDREN of each category root, not the root itself.
///    Apps and the OS expect dirs like `~/Library/Caches` to keep existing.
/// 2. We never use `unlink()` / `FileManager.removeItem`. Everything goes
///    through `NSWorkspace.shared.recycle` so the user can recover.
enum Cleaner {

    struct Result {
        var recycledCount: Int = 0
        var failedCount: Int = 0
        var bytesReclaimedEstimate: UInt64 = 0
        var firstError: Error?
    }

    /// Compute the list of child URLs that would be recycled for a set of
    /// category roots. Each root is expanded to its direct children; missing
    /// or unreadable roots are skipped.
    ///
    /// `keeping` lists folders that must survive (the paths of categories the
    /// user deselected). A kept folder inside a root is never returned, and a
    /// child that contains a kept folder is opened up instead of moved whole,
    /// so its other contents still go. Kept paths that are not strictly
    /// inside a root are ignored: a deselected parent never blocks a selected
    /// category nested in it.
    ///
    /// A root that is a symlink to a folder (a cache moved to another drive)
    /// is followed; links further down are not. Kept folders are matched both
    /// by their path and by where they really are, so a link on either side
    /// can't hide one.
    static func enumerableChildren(of roots: [URL], keeping kept: [URL] = []) -> [URL] {
        let keptComponents = kept.flatMap {
            [$0.standardizedFileURL.pathComponents, realLocation(of: $0).pathComponents]
        }
        return roots.flatMap { root in
            children(
                in: contents(ofRoot: root),
                path: root.standardizedFileURL.pathComponents,
                realPath: realLocation(of: root).pathComponents,
                keeping: keptComponents
            )
        }
    }

    /// `path` and `realPath` are the parent folder of `kids` as listed and
    /// with symlinks resolved.
    private static func children(
        in kids: [URL],
        path: [String],
        realPath: [String],
        keeping kept: [[String]]
    ) -> [URL] {
        guard !kept.isEmpty else { return kids }
        var out: [URL] = []
        for kid in kids {
            let mine = path + [kid.lastPathComponent]
            let mineReal = realPath + [kid.lastPathComponent]
            if kept.contains(mine) || kept.contains(mineReal) { continue }
            if kept.contains(where: { isStrictlyInside($0, mine) || isStrictlyInside($0, mineReal) }) {
                // Listing a symlink fails, so a link that leads to a kept
                // folder stays and its target is left alone.
                out.append(contentsOf: children(in: list(kid), path: mine, realPath: mineReal, keeping: kept))
            } else {
                out.append(kid)
            }
        }
        return out
    }

    private static func list(_ folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
    }

    // MARK: - Linked folders

    /// Direct children of a category root, following the root when it is a
    /// symlink. Children of a linked root keep the link in their path.
    static func contents(ofRoot root: URL) -> [URL] {
        let folder = folderToRead(forRoot: root)
        let kids = list(folder)
        return folder == root ? kids : kids.map { root.appending(path: $0.lastPathComponent) }
    }

    /// The folder to list for a category root. `FileManager` won't list a
    /// symlink, so a cache folder moved to another drive and linked back
    /// looked empty. A link to a whole volume, or to a folder that holds the
    /// home folder, is returned as is: that is more than a cache.
    static func folderToRead(
        forRoot root: URL,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: root.path)) != nil else { return root }
        let target = realLocation(of: root)
        let homeComponents = realLocation(of: home).pathComponents
        let targetComponents = target.pathComponents
        if targetComponents == homeComponents || isStrictlyInside(homeComponents, targetComponents) { return root }
        if (try? target.resourceValues(forKeys: [.isVolumeKey]))?.isVolume != false { return root }
        return target
    }

    /// `url` with every symlink in its path resolved.
    static func realLocation(of url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }

    /// `true` when `url` is a symlink (even a broken one) or sits below one.
    static func isReachedThroughLink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
            || realLocation(of: url).pathComponents != url.standardizedFileURL.pathComponents
    }

    /// `true` when `path` sits below `ancestor` (not equal to it).
    static func isStrictlyInside(_ path: [String], _ ancestor: [String]) -> Bool {
        path.count > ancestor.count && Array(path.prefix(ancestor.count)) == ancestor
    }

    /// Recycle a flat list of URLs in one shot. NSWorkspace handles batching
    /// internally and returns a map of original URL -> Trash URL for the
    /// successes plus a single combined error for the failures.
    ///
    /// `succeeded` holds the ORIGINAL URLs that moved (the map's keys), so
    /// callers can match them against what they asked to recycle.
    static func recycle(_ urls: [URL]) async -> (succeeded: [URL], firstError: Error?) {
        guard !urls.isEmpty else { return ([], nil) }
        return await withCheckedContinuation { cont in
            NSWorkspace.shared.recycle(urls) { mapping, error in
                cont.resume(returning: (Array(mapping.keys), error))
            }
        }
    }
}
