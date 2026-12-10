import Foundation
import Observation
import RimuCore

/// A language whose translation models are on this Mac (Settings ›
/// Translation, "DOWNLOADED").
public struct DownloadedLanguage: Equatable, Identifiable, Sendable {
    /// The language, as the core's code.
    public let code: String
    /// Bytes its models take on disk.
    public let bytes: UInt64
    /// Its models, each as source and target language.
    public let models: [TranslationModelPair]

    /// The language code.
    public var id: String { code }
}

/// One translation model: a source and a target language.
public struct TranslationModelPair: Equatable, Sendable {
    /// Source language code.
    public let from: String
    /// Target language code.
    public let to: String
}

/// Translation in the app: whether this build can translate, the model
/// downloads the notes show, and the downloaded languages in Settings.
@MainActor
@Observable
public final class TranslationModel {
    /// Whether this build can translate; without it no note is shown.
    public let isBuilt: Bool
    /// The languages mail can be translated into, as the core's codes.
    public let targets: [String]
    /// The Translation preferences.
    public let settings: TranslationSettings
    /// The download of each language's models that runs or failed, by
    /// language; a language without one has no entry.
    public internal(set) var downloads: [String: TranslationDownloadState] = [:]
    /// The downloaded languages, by name.
    public private(set) var downloaded: [DownloadedLanguage] = []

    /// The mail core.
    @ObservationIgnored private let service: MailService

    /// Create the model.
    ///
    /// - Parameters:
    ///   - service: The mail core.
    ///   - preferences: Where the Translation preferences live.
    public init(service: MailService, preferences: PreferenceStore) {
        self.service = service
        self.isBuilt = service.translationBuilt()
        let targets: [String] = service.translationTargets()
        self.targets = targets
        self.settings = TranslationSettings(store: preferences, targets: targets)
    }

    /// The language mail is translated into; `nil` when this build cannot translate.
    public var target: String? {
        isBuilt ? settings.targetLanguage : nil
    }

    /// The languages that can still be added to the ones the user reads:
    /// every language of the catalog not yet listed, by name.
    public var addableLanguages: [String] {
        targets.filter { !settings.reads($0) }.sorted {
            TranslationLanguage.name(of: $0).localizedCaseInsensitiveCompare(TranslationLanguage.name(of: $1)) == .orderedAscending
        }
    }

    /// The languages that can still be added to the ones always
    /// translated: every language of the catalog that is neither listed,
    /// nor read, nor the one mail is translated into, by name.
    public var addableAlwaysLanguages: [String] {
        addableLanguages.filter { !settings.alwaysTranslates($0) && $0 != settings.targetLanguage }
    }

    /// The languages mail can be translated into, by name (the "Translate
    /// to" menu).
    public var targetChoices: [String] {
        targets.sorted {
            TranslationLanguage.name(of: $0).localizedCaseInsensitiveCompare(TranslationLanguage.name(of: $1)) == .orderedAscending
        }
    }

    /// Download the models that translate a language into the language
    /// mail is translated into, showing the progress in `downloads`.
    ///
    /// - Parameters:
    ///   - language: The language to translate from.
    ///   - expectedBytes: The size of the download, as the note offered it.
    /// - Returns: `true` when the models are on this Mac afterwards;
    ///   `false` when the download was cancelled or failed (a failure stays
    ///   in `downloads` until the next try).
    public func download(_ language: String, expectedBytes: UInt64) async -> Bool {
        guard let target, downloads[language] == nil || downloads[language] == .failed else {
            return false
        }
        let service: MailService = self.service
        downloads[language] = .running(doneBytes: 0, totalBytes: expectedBytes)
        let progress: @Sendable (UInt64, UInt64) -> Void = { [weak self] done, total in
            Task { @MainActor [weak self] in
                // A report that arrives after the download ended changes nothing.
                if case .running = self?.downloads[language] {
                    self?.downloads[language] = .running(doneBytes: done, totalBytes: total)
                }
            }
        }
        do {
            let ended: TranslationDownload = try await Background.run {
                try service.downloadTranslationModels(from: language, to: target, progress: progress)
            }
            downloads[language] = nil
            switch ended {
            case .ready:
                await loadDownloaded()
                return true
            case .stopped:
                return false
            }
        } catch {
            downloads[language] = .failed
            return false
        }
    }

    /// Stop the running download (the note's "Cancel").
    public func cancelDownload() {
        service.stopTranslationDownload()
    }

    /// Load the downloaded languages (the pane opened, a download ended).
    public func loadDownloaded() async {
        let service: MailService = self.service
        let models: [InstalledTranslationModel] = await Background.value { service.translationModels() }
        downloaded = Self.languages(of: models)
    }

    /// Remove a downloaded language's models (its row's "Remove").
    ///
    /// - Parameter language: The language.
    /// - Returns: Whether every model was removed.
    public func remove(_ language: DownloadedLanguage) async -> Bool {
        let service: MailService = self.service
        let removed: Bool = await Background.value {
            var removed: Bool = true
            for model in language.models {
                do {
                    try service.removeTranslationModel(from: model.from, to: model.to)
                } catch {
                    removed = false
                }
            }
            return removed
        }
        await loadDownloaded()
        return removed
    }

    /// Group downloaded models by their language other than English.
    ///
    /// - Parameter models: The models on disk.
    /// - Returns: One entry per language with its models' sizes added up, by name.
    public nonisolated static func languages(of models: [InstalledTranslationModel]) -> [DownloadedLanguage] {
        var byCode: [String: (bytes: UInt64, models: [TranslationModelPair])] = [:]
        for model in models {
            let code: String = model.from == "en" ? model.to : model.from
            byCode[code, default: (0, [])].bytes += model.bytes
            byCode[code, default: (0, [])].models.append(TranslationModelPair(from: model.from, to: model.to))
        }
        return byCode.map { DownloadedLanguage(code: $0.key, bytes: $0.value.bytes, models: $0.value.models) }
            .sorted {
                TranslationLanguage.name(of: $0.code).localizedCaseInsensitiveCompare(TranslationLanguage.name(of: $1.code))
                    == .orderedAscending
            }
    }
}
