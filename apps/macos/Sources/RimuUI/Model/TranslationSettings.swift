import Foundation
import Observation

/// The names of the languages mail is translated between.
public enum TranslationLanguage {
    /// The English name of a language: "Russian", "Chinese (Traditional)".
    ///
    /// - Parameter code: The core's language code (`ru`, `zh_hant`, `nb`).
    /// - Returns: The name; the code itself for one the system has no name for.
    public static func name(of code: String) -> String {
        let identifier: String = code.replacingOccurrences(of: "_", with: "-")
        let english: Locale = Locale(identifier: "en")
        if identifier.contains("-") {
            return english.localizedString(forIdentifier: identifier) ?? code
        }
        return english.localizedString(forLanguageCode: identifier) ?? code
    }

    /// The core's code for a system language identifier, if mail can be
    /// translated into it.
    ///
    /// - Parameters:
    ///   - identifier: A language identifier (`de-DE`, `zh-Hant-TW`, `en`).
    ///   - codes: The core's codes.
    /// - Returns: The matching code (`de`, `zh_hant`, `en`), or `nil`.
    public static func code(forSystemLanguage identifier: String, among codes: [String]) -> String? {
        let language: Locale.Language = Locale.Language(identifier: identifier)
        guard let base = language.languageCode?.identifier else {
            return nil
        }
        if let script = language.script?.identifier.lowercased(), codes.contains("\(base)_\(script)") {
            return "\(base)_\(script)"
        }
        return codes.contains(base) ? base : nil
    }
}

/// The Translation preferences (Settings › Translation): the language mail
/// is translated into, the languages the user reads, which are never
/// offered for translation, and the languages that are always translated.
/// A language is in at most one of the two lists.
@MainActor
@Observable
public final class TranslationSettings {
    /// The language mail is translated into, as the core's code.
    public var targetLanguage: String {
        didSet { store.set(targetLanguage, forKey: Keys.targetLanguage) }
    }

    /// The languages the user reads, in the order they were added. Mail in
    /// one of them gets no translation note.
    public var readLanguages: [String] {
        didSet { store.set(readLanguages, forKey: Keys.readLanguages) }
    }

    /// The languages whose mail opens translated ("Always translate
    /// Russian"), in the order they were added.
    public var alwaysLanguages: [String] {
        didSet { store.set(alwaysLanguages, forKey: Keys.alwaysLanguages) }
    }

    /// Where the preferences live.
    @ObservationIgnored private let store: PreferenceStore

    /// The preference keys.
    enum Keys {
        /// The language mail is translated into.
        static let targetLanguage: String = "translation.targetLanguage"
        /// The languages the user reads.
        static let readLanguages: String = "translation.readLanguages"
        /// The languages that are always translated.
        static let alwaysLanguages: String = "translation.alwaysLanguages"
    }

    /// Read the preferences. Unset, mail is translated into the first of
    /// the system's languages it can be translated into (English when none
    /// can), the languages the user reads are the system's languages, and
    /// no language is always translated.
    ///
    /// - Parameters:
    ///   - store: Where they live.
    ///   - targets: The languages mail can be translated into (the core's codes).
    ///   - systemLanguages: The system's preferred languages, best first.
    public init(store: PreferenceStore, targets: [String], systemLanguages: [String] = Locale.preferredLanguages) {
        self.store = store
        var system: [String] = []
        for identifier in systemLanguages {
            if let code = TranslationLanguage.code(forSystemLanguage: identifier, among: targets), !system.contains(code) {
                system.append(code)
            }
        }
        let storedTarget: String? = store.object(forKey: Keys.targetLanguage) as? String
        let target: String = storedTarget.flatMap { targets.contains($0) ? $0 : nil } ?? system.first ?? "en"
        self.targetLanguage = target
        let read: [String] = store.object(forKey: Keys.readLanguages) as? [String] ?? (system.isEmpty ? [target] : system)
        self.readLanguages = read
        self.alwaysLanguages = (store.object(forKey: Keys.alwaysLanguages) as? [String] ?? []).filter { !read.contains($0) }
    }

    /// Whether the user reads a language.
    ///
    /// - Parameter code: The language.
    /// - Returns: `true` for a language in `readLanguages`.
    public func reads(_ code: String) -> Bool {
        readLanguages.contains(code)
    }

    /// Add a language the user reads ("Never translate Russian", "Add
    /// language"); it is no longer always translated.
    ///
    /// - Parameter code: The language; one already listed is left where it is.
    public func addReadLanguage(_ code: String) {
        removeAlwaysLanguage(code)
        if !readLanguages.contains(code) {
            readLanguages.append(code)
        }
    }

    /// Whether mail in a language opens translated.
    ///
    /// - Parameter code: The language.
    /// - Returns: `true` for a language in `alwaysLanguages`.
    public func alwaysTranslates(_ code: String) -> Bool {
        alwaysLanguages.contains(code)
    }

    /// Always translate a language ("Always translate Russian", "Add
    /// language"); it is no longer one the user reads.
    ///
    /// - Parameter code: The language; one already listed is left where it is.
    public func addAlwaysLanguage(_ code: String) {
        removeReadLanguage(code)
        if !alwaysLanguages.contains(code) {
            alwaysLanguages.append(code)
        }
    }

    /// Stop always translating a language (its row's "Remove").
    ///
    /// - Parameter code: The language.
    public func removeAlwaysLanguage(_ code: String) {
        if alwaysLanguages.contains(code) {
            alwaysLanguages.removeAll { $0 == code }
        }
    }

    /// Remove a language the user reads (its row's "Remove").
    ///
    /// - Parameter code: The language.
    public func removeReadLanguage(_ code: String) {
        if readLanguages.contains(code) {
            readLanguages.removeAll { $0 == code }
        }
    }
}
