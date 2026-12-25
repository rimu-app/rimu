import Foundation

/// Why a theme file was refused, as the import banner's detail says it.
public enum ThemeFileFailure: Equatable, Sendable {
    /// The file is not a Rimu theme at all: too large, not UTF-8 JSON, not
    /// an object, no `"rimu_theme": 1`, no usable name, or a `light`/`dark`
    /// that is not an object.
    case notAThemeFile
    /// It is a theme file, but its colours are missing or unusable: neither
    /// `light` nor `dark`, or a token whose value is not `#RRGGBB`/`#RRGGBBAA`.
    case missingColours

    /// The banner detail.
    public var detail: String {
        switch self {
        case .notAThemeFile:
            return "It isn't a Rimu theme file."
        case .missingColours:
            return "It is missing colours."
        }
    }
}

/// A precise reason a theme file was refused (for tests and logs); each maps
/// to one banner detail.
public enum ThemeFileError: Error, Equatable, Sendable {
    /// Larger than `ThemeFile.maxBytes`.
    case tooLarge
    /// Not UTF-8 JSON.
    case notJSON
    /// The top level is not an object.
    case notAnObject
    /// `rimu_theme` is missing or not the number 1.
    case unsupportedVersion
    /// `name` is missing, not text, empty or longer than 40 characters.
    case badName
    /// `light` or `dark` is present but not an object.
    case sectionNotAnObject(String)
    /// Neither `light` nor `dark` is present.
    case noColours
    /// A token's value is not `#RRGGBB` or `#RRGGBBAA`.
    case invalidColour(token: String)

    /// The banner detail this error shows.
    public var failure: ThemeFileFailure {
        switch self {
        case .tooLarge, .notJSON, .notAnObject, .unsupportedVersion, .badName, .sectionNotAnObject:
            return .notAThemeFile
        case .noColours, .invalidColour:
            return .missingColours
        }
    }
}

/// The theme file format (JSON, UTF-8, at most 64 KB):
/// `{ "rimu_theme": 1, "name": "Rosé Pine", "author": "optional",
/// "light": { "bg/window": "#FAF4ED", … }, "dark": { … } }`.
/// The name is 1 to 40 characters (trimmed). `light` and `dark` map token
/// names (all except traffic/*) to colours; at least one must be present,
/// and a lone one is used for both modes. A missing `border/control` takes
/// the section's `border/strong`, a missing `accent/button` its
/// `accent/default` and a missing `marker/<colour>` its `avatar/<colour>-fg`
/// (files made before those tokens existed); any other
/// missing token takes Arctic's value for the same mode; unknown keys (traffic/* included) are ignored;
/// an invalid colour of a known token fails the whole file.
public enum ThemeFile {
    /// The only format version.
    public static let version: Int = 1
    /// The largest file accepted, in bytes.
    public static let maxBytes: Int = 64 * 1024
    /// The longest name accepted, in characters.
    public static let maxNameLength: Int = 40

    /// Read a theme file.
    ///
    /// - Parameters:
    ///   - data: The file's bytes.
    ///   - origin: The origin to give the theme.
    /// - Returns: The theme, with its name as written (trimmed).
    /// - Throws: `ThemeFileError` when the file breaks a rule.
    public static func parse(_ data: Data, origin: ThemeOrigin) throws -> Theme {
        guard data.count <= maxBytes else { throw ThemeFileError.tooLarge }
        guard String(data: data, encoding: .utf8) != nil,
            let json: Any = try? JSONSerialization.jsonObject(with: data, options: [])
        else { throw ThemeFileError.notJSON }
        guard let object = json as? [String: Any] else { throw ThemeFileError.notAnObject }
        // Files written while the app was called Kitte or Shide say `kitte_theme` or `shide_theme`; all are read.
        let versionKey: String? = (["rimu_theme"] + legacyVersionKeys).first { object[$0] != nil }
        guard isVersionOne(versionKey.flatMap { object[$0] }) else {
            throw ThemeFileError.unsupportedVersion
        }
        guard let rawName = object["name"] as? String else { throw ThemeFileError.badName }
        let name: String = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...maxNameLength).contains(name.count) else { throw ThemeFileError.badName }
        let author: String? = (object["author"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let light: [ThemeToken: ThemeColor]? = try section(object, "light")
        let dark: [ThemeToken: ThemeColor]? = try section(object, "dark")
        let arctic: Theme = BuiltInThemes.arctic
        switch (light, dark) {
        case (nil, nil):
            throw ThemeFileError.noColours
        case (let light?, nil):
            let set: ColorSet = ColorSet(scheme: .light, colors: light, fallback: arctic.light)
            return Theme(name: name, author: author, light: set, dark: set, origin: origin)
        case (nil, let dark?):
            let set: ColorSet = ColorSet(scheme: .dark, colors: dark, fallback: arctic.dark)
            return Theme(name: name, author: author, light: set, dark: set, origin: origin)
        case (let light?, let dark?):
            return Theme(
                name: name, author: author,
                light: ColorSet(scheme: .light, colors: light, fallback: arctic.light),
                dark: ColorSet(scheme: .dark, colors: dark, fallback: arctic.dark), origin: origin)
        }
    }

    /// Write a theme as a file that reads back to the same theme: every token
    /// in each set, a single-set theme with only its one section.
    ///
    /// - Parameter theme: The theme.
    /// - Returns: Pretty-printed UTF-8 JSON with sorted keys.
    public static func serialize(_ theme: Theme) -> Data {
        var object: [String: Any] = ["rimu_theme": version, "name": theme.name]
        if let author = theme.author {
            object["author"] = author
        }
        if theme.hasSingleSet {
            object[sectionName(theme.light.scheme)] = colours(theme.light)
        } else {
            object["light"] = colours(theme.light)
            object["dark"] = colours(theme.dark)
        }
        // Only strings, numbers and dictionaries: serialisation cannot fail.
        return (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }

    /// The version keys of theme files from when the app was called Kitte
    /// and Shide, newest first. Read when `rimu_theme` is absent; never written.
    static let legacyVersionKeys: [String] = ["kitte_theme", "shide_theme"]

    /// Whether `rimu_theme` is the number 1 (not `true`, not "1").
    ///
    /// - Parameter value: The value read.
    /// - Returns: `true` for the number 1.
    private static func isVersionOne(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return false }
        return number.doubleValue == Double(version)
    }

    /// Read one colour section.
    ///
    /// - Parameters:
    ///   - object: The file's top-level object.
    ///   - key: "light" or "dark".
    /// - Returns: The known tokens' colours with the derived tokens filled in
    ///   (`withDerivedTokens`), or `nil` when the section is absent.
    /// - Throws: `sectionNotAnObject` or `invalidColour`.
    private static func section(_ object: [String: Any], _ key: String) throws -> [ThemeToken: ThemeColor]? {
        guard let value = object[key], !(value is NSNull) else { return nil }
        guard let entries = value as? [String: Any] else { throw ThemeFileError.sectionNotAnObject(key) }
        var colours: [ThemeToken: ThemeColor] = [:]
        for (name, raw) in entries {
            guard let token = ThemeToken(rawValue: name) else { continue }
            guard let text = raw as? String, let colour = ThemeColor(hex: text) else {
                throw ThemeFileError.invalidColour(token: name)
            }
            colours[token] = colour
        }
        return withDerivedTokens(colours)
    }

    /// The tokens added after theme files existed, each with the token of the
    /// same file it copies when the file does not give it: a control outline
    /// is the file's strong border, a primary button's fill its accent, an
    /// account shape's colour the initials colour of the same name.
    static let derivedTokens: [(token: ThemeToken, source: ThemeToken)] = [
        (.borderControl, .borderStrong),
        (.accentButton, .accentDefault),
        (.markerBlue, .avatarBlueFg),
        (.markerGreen, .avatarGreenFg),
        (.markerAmber, .avatarAmberFg),
        (.markerCoral, .avatarCoralFg),
        (.markerPink, .avatarPinkFg),
        (.markerViolet, .avatarVioletFg),
    ]

    /// A section's colours with each derived token the section lacks copied
    /// from its source token, when the section gives that one; anything
    /// still missing later takes Arctic's value.
    ///
    /// - Parameter colours: The colours a section gives.
    /// - Returns: The colours with the derived tokens filled in where possible.
    static func withDerivedTokens(_ colours: [ThemeToken: ThemeColor]) -> [ThemeToken: ThemeColor] {
        var completed: [ThemeToken: ThemeColor] = colours
        for (token, source) in derivedTokens where completed[token] == nil {
            if let value = colours[source] {
                completed[token] = value
            }
        }
        return completed
    }

    /// A set's colours as file entries.
    ///
    /// - Parameter set: The set.
    /// - Returns: Token name to `#RRGGBB(AA)`.
    private static func colours(_ set: ColorSet) -> [String: String] {
        Dictionary(uniqueKeysWithValues: ThemeToken.allCases.map { ($0.rawValue, set[$0].hex) })
    }

    /// The section key of an appearance.
    ///
    /// - Parameter scheme: The appearance.
    /// - Returns: "light" or "dark".
    private static func sectionName(_ scheme: ReadingAppearance) -> String {
        switch scheme {
        case .light:
            return "light"
        case .dark:
            return "dark"
        }
    }
}
