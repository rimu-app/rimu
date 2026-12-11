import AppKit
import Foundation
import Observation

/// Reading preferences kept in the preference store, shown in Settings ›
/// Reading: the font of emails that don't choose their own ("Email font"),
/// the text size and whether emails are simplified. All apply live: the
/// font and size through `ActiveReadingStyle`, which every message body
/// reads, and "Simplify emails" as the default of `SimplifiedChoices`.
@MainActor
@Observable
public final class ReadingSettings {
    /// The text sizes on offer, in points.
    public nonisolated static let textSizes: [Int] = [13, 14, 15, 16, 17, 18, 20]
    /// The text size when none (or one not on offer) was chosen.
    public nonisolated static let defaultTextSize: Int = 15
    /// The serif family listed first after "System".
    public nonisolated static let serifFamily: String = "New York"
    /// The label of the system font, the default "Email font".
    public nonisolated static let systemTitle: String = "System"

    /// The font family of emails that don't choose their own; `nil` is the
    /// system font ("System").
    public var fontFamily: String? {
        didSet {
            store.set(Self.normalized(fontFamily), forKey: Keys.fontFamily)
            ActiveReadingStyle.shared.apply(style)
        }
    }

    /// The text size of emails, in points (one of `textSizes`).
    public var textSize: Int {
        didSet {
            store.set(textSize, forKey: Keys.textSize)
            ActiveReadingStyle.shared.apply(style)
        }
    }

    /// Whether every email is shown in the user's font and colours, without
    /// the sender's layout ("Simplify emails"). Off by default.
    public var simplifiesEmails: Bool {
        didSet { store.set(simplifiesEmails, forKey: Keys.simplifiesEmails) }
    }

    /// Where the installed font families come from (the system's list in the
    /// app; tests replace it).
    @ObservationIgnored var installedFamilySource: () -> [String] = { ReadingSettings.installedFamilies }

    /// The font menu's families after "System", as last read by
    /// `reloadFontMenuFamilies()`; `nil` until then.
    @ObservationIgnored private var cachedMenuFamilies: [String]?

    /// Where the preferences live.
    @ObservationIgnored private let store: PreferenceStore

    /// The preference keys.
    enum Keys {
        /// The font family; absent for System.
        static let fontFamily: String = "reading.fontFamily"
        /// The text size in points.
        static let textSize: String = "reading.textSize"
        /// Whether emails are simplified.
        static let simplifiesEmails: String = "reading.simplifyEmails"
    }

    /// Read the preferences (System, 15 pt, not simplified when unset; an
    /// empty family counts as System and a size not on offer as unset).
    ///
    /// - Parameter store: Where they live.
    public init(store: PreferenceStore) {
        self.store = store
        self.fontFamily = Self.normalized(store.object(forKey: Keys.fontFamily) as? String)
        let size: Int? = (store.object(forKey: Keys.textSize) as? NSNumber)?.intValue
        self.textSize = size.flatMap { Self.textSizes.contains($0) ? $0 : nil } ?? Self.defaultTextSize
        self.simplifiesEmails = store.object(forKey: Keys.simplifiesEmails) as? Bool ?? false
        ActiveReadingStyle.shared.apply(style)
    }

    /// The font and size as the style message bodies are drawn with
    /// (`ActiveReadingStyle`, which this model keeps current).
    public var style: ReadingStyle {
        ReadingStyle(fontFamily: Self.normalized(fontFamily), textSize: textSize)
    }

    /// The "Email font" button's label: "System" for the system font, else the family.
    public var fontTitle: String {
        fontFamily ?? Self.systemTitle
    }

    /// The font menu's families after "System": the ones read when the menu
    /// last opened (read now if it never did).
    public var fontMenuFamilies: [String] {
        if let cachedMenuFamilies {
            return cachedMenuFamilies
        }
        return reloadFontMenuFamilies()
    }

    /// Read the installed font families again for the font menu (when it opens).
    ///
    /// - Returns: The menu's families after "System" (see `fontFamilies(installed:)`).
    @discardableResult
    public func reloadFontMenuFamilies() -> [String] {
        let families: [String] = Self.fontFamilies(installed: installedFamilySource())
        cachedMenuFamilies = families
        return families
    }

    /// The font menu's families after "System": New York first, then the
    /// installed families A to Z ignoring case, without hidden families
    /// (names starting with ".") and without repeats.
    ///
    /// - Parameter installed: The installed font families.
    /// - Returns: The families in menu order.
    public nonisolated static func fontFamilies(installed: [String]) -> [String] {
        var seen: Set<String> = [serifFamily]
        var others: [String] = []
        for family: String in installed where !family.hasPrefix(".") && !family.isEmpty {
            if seen.insert(family).inserted {
                others.append(family)
            }
        }
        others.sort { $0.caseInsensitiveCompare($1) == .orderedAscending }
        return [serifFamily] + others
    }

    /// The font families installed on this Mac.
    public static var installedFamilies: [String] {
        NSFontManager.shared.availableFontFamilies
    }

    /// A family as stored: `nil` for System or an empty name.
    ///
    /// - Parameter family: The family.
    /// - Returns: The family, or `nil`.
    private nonisolated static func normalized(_ family: String?) -> String? {
        guard let family, !family.isEmpty else {
            return nil
        }
        return family
    }
}
