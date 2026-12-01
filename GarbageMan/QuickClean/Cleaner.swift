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
    static func enumerableChildren(of roots: [URL], keeping kept: [URL] = []) -> [URL] {
        let keptComponents = kept.map { $0.standardizedFileURL.pathComponents }
        var out: [URL] = []
        for root in roots {
            let rootComponents = root.standardizedFileURL.pathComponents
            let inside = keptComponents.filter { isStrictlyInside($0, rootComponents) }
            out.append(contentsOf: children(of: root, keeping: inside))
        }
        return out
    }

    private static func children(of folder: URL, keeping kept: [[String]]) -> [URL] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else { return [] }
        guard let kids = try? fm.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }
        guard !kept.isEmpty else { return kids }

        var out: [URL] = []
        for kid in kids {
            let mine = kid.standardizedFileURL.pathComponents
            if kept.contains(mine) { continue }
            let below = kept.filter { isStrictlyInside($0, mine) }
            if below.isEmpty {
                out.append(kid)
            } else {
                out.append(contentsOf: children(of: kid, keeping: below))
            }
        }
        return out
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
