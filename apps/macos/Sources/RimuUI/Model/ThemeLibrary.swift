import Foundation
import Observation

/// A failed import: the file's name and why, shown as the Danger banner
/// "Couldn't read <file>" with the failure's detail.
public struct ThemeImportFailure: Equatable, Sendable {
    /// The file's name (last path component).
    public let fileName: String
    /// Why it was refused.
    public let failure: ThemeFileFailure

    /// The banner: "Couldn't read <file>", the detail, no action.
    public var banner: BannerContent {
        BannerContent(kind: .danger, title: "Couldn't read \(fileName)", detail: failure.detail, action: "")
    }
}

/// A removed imported theme, kept so Undo can bring it back as it was.
public struct RemovedTheme: Equatable, Sendable {
    /// The theme.
    public let theme: Theme
    /// The file's bytes as they were stored.
    public let data: Data
    /// Whether it was the selected theme.
    public let wasSelected: Bool
}

/// The themes: the built-ins, then the imported ones in import order, and
/// the selected one (kept in the preference store; the default when unset or
/// gone). Imported files are copied, byte for byte, into a folder of the
/// data directory (`<data>/themes`), named `<sequence>-<name>.json` so the
/// folder's sorted order is the import order.
@MainActor
@Observable
public final class ThemeLibrary {
    /// The themes in picker order.
    public private(set) var themes: [Theme] = BuiltInThemes.all
    /// The selected theme's name as stored (may name a theme that is gone).
    public private(set) var selectedName: String
    /// The last import failure, shown until the next successful import or
    /// until the Appearance pane is left.
    public private(set) var importFailure: ThemeImportFailure?

    /// The folder of imported files.
    @ObservationIgnored private let folder: URL
    /// Where the selection is kept.
    @ObservationIgnored private let store: PreferenceStore
    /// File access.
    @ObservationIgnored private let fileManager: FileManager
    /// Whether a selection is written to the preference store (off in snapshot runs).
    @ObservationIgnored var persistsSelection: Bool = true

    /// The preference key of the selected theme's name.
    static let selectionKey: String = "appearance.colorTheme"
    /// The folder's name inside the data directory.
    public static let folderName: String = "themes"

    /// Create the library and read the imported themes.
    ///
    /// - Parameters:
    ///   - folder: The folder of imported files (`<data>/themes`); created on the first import.
    ///   - store: Where the selection is kept.
    ///   - fileManager: File access.
    public init(folder: URL, store: PreferenceStore, fileManager: FileManager = .default) {
        self.folder = folder
        self.store = store
        self.fileManager = fileManager
        self.selectedName = store.object(forKey: Self.selectionKey) as? String ?? BuiltInThemes.standard.name
        reload()
    }

    /// The folder for a data directory.
    ///
    /// - Parameter dataDirectory: The data directory.
    /// - Returns: `<data>/themes`.
    public static func folder(in dataDirectory: DataDirectory) -> URL {
        dataDirectory.url.appendingPathComponent(folderName, isDirectory: true)
    }

    /// The active theme: the selected one, or the default when it is gone.
    public var active: Theme {
        themes.first { $0.name == selectedName } ?? BuiltInThemes.standard
    }

    /// The imported themes, in import order.
    public var imported: [Theme] {
        themes.filter { $0.origin != .builtIn }
    }

    /// Apply a theme (a click on its card).
    ///
    /// - Parameter name: The theme's name.
    public func select(_ name: String) {
        selectedName = name
        if persistsSelection {
            store.set(name, forKey: Self.selectionKey)
        }
    }

    /// Import a theme file's bytes. A name that matches an imported theme
    /// replaces it (in its place); a built-in name gets " 2". The file is
    /// copied into the folder and the new theme is selected; the failure
    /// banner clears. On failure nothing changes but the banner.
    ///
    /// - Parameters:
    ///   - data: The file's bytes.
    ///   - fileName: The file's name, for the banner.
    /// - Returns: The imported theme, or `nil` when the file was refused.
    @discardableResult
    public func importTheme(data: Data, fileName: String) -> Theme? {
        let parsed: Theme
        do {
            parsed = try ThemeFile.parse(data, origin: .builtIn)
        } catch let error as ThemeFileError {
            importFailure = ThemeImportFailure(fileName: fileName, failure: error.failure)
            return nil
        } catch {
            importFailure = ThemeImportFailure(fileName: fileName, failure: .notAThemeFile)
            return nil
        }
        let name: String = Self.importedName(parsed.name)
        let replaced: Theme? = imported.first { $0.name == name }
        let stored: String = replaced.flatMap(Self.fileName(of:)) ?? nextFileName(for: name)
        do {
            try write(data, to: stored)
        } catch {
            importFailure = ThemeImportFailure(fileName: fileName, failure: .notAThemeFile)
            return nil
        }
        reload()
        importFailure = nil
        select(name)
        return active
    }

    /// Import a file from disk (at most `ThemeFile.maxBytes` are read).
    ///
    /// - Parameter url: The file.
    /// - Returns: The imported theme, or `nil` when it was refused.
    @discardableResult
    public func importFile(at url: URL) -> Theme? {
        let data: Data
        do {
            let handle: FileHandle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            data = try handle.read(upToCount: ThemeFile.maxBytes + 1) ?? Data()
        } catch {
            importFailure = ThemeImportFailure(fileName: url.lastPathComponent, failure: .notAThemeFile)
            return nil
        }
        return importTheme(data: data, fileName: url.lastPathComponent)
    }

    /// Remove an imported theme (its x). Removing the selected theme selects the default.
    ///
    /// - Parameter name: The theme's name.
    /// - Returns: What Undo needs, or `nil` for a built-in or unknown name.
    @discardableResult
    public func remove(_ name: String) -> RemovedTheme? {
        guard let theme = imported.first(where: { $0.name == name }), let file = Self.fileName(of: theme) else {
            return nil
        }
        let url: URL = folder.appendingPathComponent(file)
        guard let data = try? Data(contentsOf: url) else { return nil }
        try? fileManager.removeItem(at: url)
        let wasSelected: Bool = active.name == name
        reload()
        if wasSelected {
            select(BuiltInThemes.standard.name)
        }
        return RemovedTheme(theme: theme, data: data, wasSelected: wasSelected)
    }

    /// Undo a removal: the file goes back in its place, and the selection
    /// too when it was selected.
    ///
    /// - Parameter removed: What `remove` returned.
    /// - Throws: Why the file could not be written; nothing changed then.
    public func restore(_ removed: RemovedTheme) throws {
        guard let file = Self.fileName(of: removed.theme) else { return }
        try write(removed.data, to: file)
        reload()
        if removed.wasSelected {
            select(removed.theme.name)
        }
    }

    /// The active theme as a theme file that imports back identically.
    ///
    /// - Returns: The file's bytes.
    public func exportActive() -> Data {
        ThemeFile.serialize(active)
    }

    /// The export file's suggested name: "<name>.json".
    public var exportFileName: String {
        "\(active.name).json"
    }

    /// Clear the failure banner (the pane was left).
    public func clearImportFailure() {
        importFailure = nil
    }

    /// Show a failure banner (snapshot runs).
    ///
    /// - Parameter failure: The failure.
    func showImportFailure(_ failure: ThemeImportFailure) {
        importFailure = failure
    }

    /// The name an imported theme gets: its own, or with " 2" when a built-in has it.
    ///
    /// - Parameter name: The name in the file.
    /// - Returns: The name to show.
    static func importedName(_ name: String) -> String {
        BuiltInThemes.named(name) == nil ? name : "\(name) 2"
    }

    /// Read every imported file in the folder (sorted by file name); files
    /// that no longer parse are skipped. Later files with a name already
    /// taken are skipped too.
    private func reload() {
        let files: [String] = ((try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasSuffix(".json") }
            .sorted()
        var loaded: [Theme] = BuiltInThemes.all
        for file in files {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(file)),
                let theme = try? ThemeFile.parse(data, origin: .imported(fileName: file))
            else { continue }
            let named: Theme = theme.renamed(Self.importedName(theme.name))
            guard !loaded.contains(where: { $0.name == named.name }) else { continue }
            loaded.append(named)
        }
        themes = loaded
    }

    /// Write a file into the folder, creating it first.
    ///
    /// - Parameters:
    ///   - data: The bytes.
    ///   - file: The file name.
    /// - Throws: When the folder or file cannot be written.
    private func write(_ data: Data, to file: String) throws {
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appendingPathComponent(file), options: .atomic)
    }

    /// The next free file name: a sequence number past every file's, then a
    /// safe form of the theme's name.
    ///
    /// - Parameter name: The theme's name.
    /// - Returns: For example "0003-rose-pine.json".
    private func nextFileName(for name: String) -> String {
        let files: [String] = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
        let highest: Int = files.compactMap { Int($0.prefix(4)) }.max() ?? 0
        let slug: String = String(
            name.lowercased().unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? Character($0) : "-" }
        )
        return String(format: "%04d-%@.json", highest + 1, String(slug.prefix(40)))
    }

    /// The stored file name of an imported theme.
    ///
    /// - Parameter theme: The theme.
    /// - Returns: Its file name, or `nil` for a built-in.
    private static func fileName(of theme: Theme) -> String? {
        switch theme.origin {
        case .builtIn:
            return nil
        case .imported(let fileName):
            return fileName
        }
    }
}
