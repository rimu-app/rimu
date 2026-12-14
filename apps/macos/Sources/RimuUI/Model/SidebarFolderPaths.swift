import Foundation

/// Path arithmetic for the sidebar's label tree ("Clients/Acme"), with the
/// server's hierarchy delimiter. Pure.
public enum SidebarFolderPaths {
    /// Whether a path is a given one or lies under it.
    ///
    /// - Parameters:
    ///   - path: The path tested ("Clients/Acme").
    ///   - ancestor: The path it may lie under ("Clients").
    ///   - delimiter: What joins the parts.
    /// - Returns: `true` for the path itself and every path under it, not for "ClientsX".
    public static func isSelfOrDescendant(_ path: String, of ancestor: String, delimiter: Character) -> Bool {
        path == ancestor || path.hasPrefix(ancestor + String(delimiter))
    }

    /// A path after the folder at `oldPath` became `newPath`: the folder
    /// itself and every folder under it move; other paths stay.
    ///
    /// - Parameters:
    ///   - path: The path to move.
    ///   - oldPath: The renamed folder's old path.
    ///   - newPath: Its new path.
    ///   - delimiter: What joins the parts.
    /// - Returns: The path after the rename.
    public static func moved(_ path: String, from oldPath: String, to newPath: String, delimiter: Character) -> String {
        guard isSelfOrDescendant(path, of: oldPath, delimiter: delimiter) else {
            return path
        }
        return newPath + path.dropFirst(oldPath.count)
    }

    /// The path of a folder's parent.
    ///
    /// - Parameters:
    ///   - path: The folder's path.
    ///   - delimiter: What joins the parts.
    /// - Returns: The parent's path, or `nil` at the top level.
    public static func parent(of path: String, delimiter: Character) -> String? {
        guard let index = path.lastIndex(of: delimiter) else {
            return nil
        }
        let parent: String = String(path[..<index])
        return parent.isEmpty ? nil : parent
    }

    /// The path a folder gets with another own name under the same parent.
    ///
    /// - Parameters:
    ///   - path: The folder's path.
    ///   - name: Its new own name.
    ///   - delimiter: What joins the parts.
    /// - Returns: The new path ("Clients/Acme 2026" for "Clients/Acme").
    public static func renamed(_ path: String, to name: String, delimiter: Character) -> String {
        guard let parent = parent(of: path, delimiter: delimiter) else {
            return name
        }
        return "\(parent)\(delimiter)\(name)"
    }
}

extension SidebarFolderPaths {
    /// Where a new folder's name field goes among the visible label rows:
    /// right after the parent's last visible row (itself or one under it),
    /// one level deeper; at the end of the list, at the top level, without a
    /// parent or when the parent is not listed.
    ///
    /// - Parameters:
    ///   - rows: The visible label rows, top to bottom.
    ///   - parentPath: The parent's path, or `nil` for the top level.
    ///   - delimiter: What joins the paths' parts.
    /// - Returns: The index the field is inserted at, and its depth.
    public static func newRowPlace(
        in rows: [LabelRow], parentPath: String?, delimiter: Character
    ) -> (index: Int, depth: Int) {
        guard let parentPath, let parent = rows.firstIndex(where: { $0.path == parentPath }) else {
            return (rows.count, 0)
        }
        var end: Int = parent + 1
        while end < rows.count, isSelfOrDescendant(rows[end].path, of: parentPath, delimiter: delimiter) {
            end += 1
        }
        return (end, rows[parent].depth + 1)
    }
}
