import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// Translation: the note's text and links per state (Figma 453:399), the
/// preferences, the reader's translated renders, the model downloads and
/// the Settings menus' placement.
@MainActor
final class TranslationTests: XCTestCase {
    /// A fake core with one Russian message (id 1) and one without a known
    /// language (id 2) in an inbox.
    ///
    /// - Returns: The service.
    private func service() -> FakeMailService {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "me@example.com")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addMessages([1, 2], to: 10)
        service.languagesByMessage = [1: "ru"]
        return service
    }

    /// The shown message of a reader.
    ///
    /// - Parameter reader: The reader.
    /// - Returns: Its first message.
    private func message(_ reader: ReaderModel) throws -> ThreadMessage {
        try XCTUnwrap(reader.state.messages.first)
    }

    /// The document of a reader's shown message.
    ///
    /// - Parameter reader: The reader.
    /// - Returns: The rendered document.
    private func document(_ reader: ReaderModel) throws -> String {
        guard case .loaded(let body) = try message(reader).body else {
            XCTFail("the body is not loaded")
            return ""
        }
        return body.document
    }

    /// Each state's summary and links, word for word as drawn.
    func testNoteTextPerState() {
        func note(_ state: TranslationNoteState) -> TranslationNote {
            TranslationNote(language: "ru", state: state)
        }
        XCTAssertEqual(note(.offered).summary, "Russian")
        XCTAssertEqual(
            note(.offered).links.map(\.title), ["Translate", "Always translate Russian", "Never translate Russian"])
        XCTAssertEqual(note(.offered).links.map(\.action), [.translate, .alwaysTranslate, .neverTranslate])

        let needed: TranslationNote = note(.downloadNeeded(bytes: 31_200_000))
        XCTAssertEqual(needed.summary, "Russian")
        XCTAssertEqual(
            needed.links.map(\.title),
            ["Download and translate · 31 MB", "Always translate Russian", "Never translate Russian"])
        XCTAssertEqual(needed.links.map(\.action), [.downloadAndTranslate, .alwaysTranslate, .neverTranslate])

        let downloading: TranslationNote = note(.downloading(doneBytes: 12_000_000, totalBytes: 31_000_000))
        XCTAssertEqual(downloading.summary, "Downloading Russian · 12 of 31 MB")
        XCTAssertEqual(downloading.links, [TranslationLink(title: "Cancel", action: .cancelDownload)])

        XCTAssertEqual(note(.translating).summary, "Translating")
        XCTAssertEqual(note(.translating).links, [])

        XCTAssertEqual(note(.translated).summary, "Translated from Russian")
        XCTAssertEqual(note(.translated).links.map(\.title), ["Always translate Russian", "Show original"])
        XCTAssertEqual(note(.translated).links.map(\.action), [.alwaysTranslate, .showOriginal])

        XCTAssertEqual(note(.failed).summary, "Couldn't download Russian")
        XCTAssertEqual(note(.failed).links, [TranslationLink(title: "Try again", action: .tryAgain)])
    }

    /// A language that is always translated is not offered "Always
    /// translate" again, in any state.
    func testNoteOfAnAlwaysTranslatedLanguage() {
        func titles(_ state: TranslationNoteState) -> [String] {
            TranslationNote(language: "ru", state: state, isAlways: true).links.map(\.title)
        }
        XCTAssertEqual(titles(.offered), ["Translate", "Never translate Russian"])
        XCTAssertEqual(titles(.downloadNeeded(bytes: 31_000_000)), ["Download and translate · 31 MB", "Never translate Russian"])
        XCTAssertEqual(titles(.translated), ["Show original"])
    }

    /// A language is read or always translated, never both, and the
    /// always-translated ones are stored.
    func testAlwaysLanguagesAreStoredAndExcludeReadOnes() {
        let store: MemoryPreferences = MemoryPreferences()
        let targets: [String] = ["de", "en", "fr", "ru"]
        let settings: TranslationSettings = TranslationSettings(store: store, targets: targets, systemLanguages: ["en", "ru"])
        XCTAssertEqual(settings.alwaysLanguages, [])
        settings.addAlwaysLanguage("fr")
        settings.addAlwaysLanguage("fr")
        settings.addAlwaysLanguage("ru")
        XCTAssertEqual(settings.alwaysLanguages, ["fr", "ru"])
        XCTAssertEqual(settings.readLanguages, ["en"], "an always-translated language is no longer read")
        XCTAssertTrue(settings.alwaysTranslates("ru"))

        settings.addReadLanguage("fr")
        XCTAssertEqual(settings.alwaysLanguages, ["ru"], "a read language is no longer always translated")
        let again: TranslationSettings = TranslationSettings(store: store, targets: targets, systemLanguages: ["en"])
        XCTAssertEqual(again.alwaysLanguages, ["ru"])
        again.removeAlwaysLanguage("ru")
        XCTAssertEqual(again.alwaysLanguages, [])
    }

    /// Mail in an always-translated language opens translated when its
    /// models are on this Mac; "Show original" holds for that message, and
    /// without the models nothing is translated or downloaded.
    func testAlwaysTranslatedMailOpensTranslated() async throws {
        let service: FakeMailService = service()
        var always: [String] = ["ru"]
        let reader: ReaderModel = ReaderModel(service: service, translationTarget: { "en" }, alwaysTranslated: { always })
        await reader.show(FakeMailService.row(id: 1, read: true), conversation: false)
        XCTAssertEqual(try message(reader).translation, .original, "the models are not downloaded")
        XCTAssertEqual(try message(reader).translatable?.downloadBytes, FakeMailService.translationModelBytes)

        service.installedTranslationModels = ["ru-en": 31_000_000]
        await reader.show(FakeMailService.row(id: 1, read: true), conversation: false)
        XCTAssertEqual(try message(reader).translation, .translated(subject: "Translated subject"))
        XCTAssertTrue(try document(reader).hasPrefix("[ru>en]"))

        await reader.showOriginal(1)
        XCTAssertEqual(try message(reader).translation, .original)
        await reader.show(FakeMailService.row(id: 1, read: true), conversation: false)
        XCTAssertEqual(try message(reader).translation, .original, "Show original holds for the message")

        try await reader.translate(1)
        XCTAssertEqual(try message(reader).translation, .translated(subject: "Translated subject"))

        always = []
        await reader.show(FakeMailService.row(id: 2, read: true), conversation: false)
        XCTAssertEqual(try message(reader).translation, .original)
    }

    /// "Always translate Russian" in the note: downloads the models when
    /// they are missing, translates the message, lists the language, and
    /// the note no longer offers it.
    func testAlwaysTranslateThroughTheWindowModel() async throws {
        let service: FakeMailService = service()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        model.translation.settings.targetLanguage = "en"
        model.translation.settings.readLanguages = ["en"]
        model.translation.settings.alwaysLanguages = []
        let reader: ReaderModel = model.reader
        await reader.show(FakeMailService.row(id: 1, read: true), conversation: false)
        XCTAssertEqual(model.translationNote(for: try message(reader))?.links.map(\.action).contains(.alwaysTranslate), true)

        await model.translation(.alwaysTranslate, messageID: 1, in: reader)
        XCTAssertEqual(model.translation.settings.alwaysLanguages, ["ru"])
        XCTAssertEqual(model.translation.downloaded.map(\.code), ["ru"])
        let note: TranslationNote = try XCTUnwrap(model.translationNote(for: try message(reader)))
        XCTAssertEqual(note.state, .translated)
        XCTAssertEqual(note.links.map(\.title), ["Show original"])

        XCTAssertEqual(model.generalMenuRows(.addAlwaysLanguage).map(\.title), ["French", "German"])
        model.toggleGeneralMenu(.addAlwaysLanguage)
        model.chooseGeneralMenuRow(1)
        XCTAssertEqual(model.translation.settings.alwaysLanguages, ["ru", "de"])
        XCTAssertEqual(PopUpMenuPlacement(menu: .addAlwaysLanguage), PopUpMenuPlacement(menu: .addReadLanguage))

        await model.translation(.showOriginal, messageID: 1, in: reader)
        await model.translation(.neverTranslate, messageID: 1, in: reader)
        XCTAssertEqual(model.translation.settings.alwaysLanguages, ["de"])
        XCTAssertEqual(model.translation.settings.readLanguages, ["en", "ru"])
    }

    /// On the line shared with the remote content note: one link, the
    /// language's links in the chevron's menu, and no summary before translating.
    func testCompactNoteKeepsOneLinkAndMovesTheRestIntoTheMenu() {
        func note(_ state: TranslationNoteState, isAlways: Bool = false) -> TranslationNote {
            TranslationNote(language: "fr", state: state, isAlways: isAlways)
        }
        let menu: [String] = ["Always translate French", "Never translate French"]
        XCTAssertNil(note(.offered).compactSummary)
        XCTAssertEqual(note(.offered).compactLinks.map(\.title), ["Translate"])
        XCTAssertEqual(note(.offered).menuLinks.map(\.title), menu)
        XCTAssertEqual(note(.offered).menuLinks.map(\.action), [.alwaysTranslate, .neverTranslate])

        let needed: TranslationNote = note(.downloadNeeded(bytes: 29_000_000))
        XCTAssertNil(needed.compactSummary)
        XCTAssertEqual(needed.compactLinks.map(\.title), ["Download and translate · 29 MB"])
        XCTAssertEqual(needed.menuLinks.map(\.title), menu)

        XCTAssertEqual(note(.translated).compactSummary, "Translated from French")
        XCTAssertEqual(note(.translated).compactLinks.map(\.title), ["Show original"])
        XCTAssertEqual(note(.translated).menuLinks.map(\.title), menu)
        XCTAssertEqual(note(.translated, isAlways: true).menuLinks.map(\.title), ["Never translate French"])

        let downloading: TranslationNote = note(.downloading(doneBytes: 12_000_000, totalBytes: 29_000_000))
        XCTAssertEqual(downloading.compactSummary, "Downloading French · 12 of 29 MB")
        XCTAssertEqual(downloading.compactLinks.map(\.title), ["Cancel"])
        XCTAssertEqual(downloading.menuLinks, [])
        XCTAssertEqual(note(.translating).compactSummary, "Translating")
        XCTAssertEqual(note(.translating).compactLinks, [])
        XCTAssertEqual(note(.translating).menuLinks, [])
        XCTAssertEqual(note(.failed).compactSummary, "Couldn't download French")
        XCTAssertEqual(note(.failed).compactLinks.map(\.title), ["Try again"])
        XCTAssertEqual(note(.failed).menuLinks, [])
    }

    /// The translation menu is open for one message at a time and never
    /// with the note's other popovers.
    func testTranslationMenuOpensOneAtATime() async {
        let reader: ReaderModel = ReaderModel(service: service(), translationTarget: { "en" })
        reader.toggleTranslationMenu(for: 1)
        XCTAssertEqual(reader.translationMenu, 1)
        reader.toggleTranslationMenu(for: 2)
        XCTAssertEqual(reader.translationMenu, 2)
        reader.toggleTranslationMenu(for: 2)
        XCTAssertNil(reader.translationMenu)

        reader.toggleTrackers(for: 1)
        reader.toggleTranslationMenu(for: 1)
        XCTAssertNil(reader.trackersPopover)
        reader.toggleWhy(for: 1)
        XCTAssertNil(reader.translationMenu)
        reader.toggleTranslationMenu(for: 1)
        XCTAssertNil(reader.whyPopover)
        reader.toggleTrackers(for: 1)
        XCTAssertNil(reader.translationMenu)

        reader.toggleTranslationMenu(for: 1)
        await reader.show(FakeMailService.row(id: 2, read: true), conversation: false)
        XCTAssertNil(reader.translationMenu, "another conversation closes it")
        reader.toggleTranslationMenu(for: 2)
        reader.closeTranslationMenu()
        XCTAssertNil(reader.translationMenu)
    }

    /// Sizes are whole megabytes, never "0 MB" for something to download.
    func testMegabytes() {
        XCTAssertEqual(TranslationNote.megabytes(0), 0)
        XCTAssertEqual(TranslationNote.megabytes(200_000), 1)
        XCTAssertEqual(TranslationNote.megabytes(25_400_000), 25)
        XCTAssertEqual(TranslationNote.megabytes(25_600_000), 26)
    }

    /// Language names are English; a system language maps to the core's code.
    func testLanguageNamesAndCodes() {
        XCTAssertEqual(TranslationLanguage.name(of: "ru"), "Russian")
        let traditional: String = TranslationLanguage.name(of: "zh_hant")
        XCTAssertTrue(traditional.contains("Chinese") && traditional.contains("Traditional"), traditional)
        let codes: [String] = ["de", "en", "zh", "zh_hant"]
        XCTAssertEqual(TranslationLanguage.code(forSystemLanguage: "de-DE", among: codes), "de")
        XCTAssertEqual(TranslationLanguage.code(forSystemLanguage: "zh-Hant-TW", among: codes), "zh_hant")
        XCTAssertEqual(TranslationLanguage.code(forSystemLanguage: "zh-Hans-CN", among: codes), "zh")
        XCTAssertNil(TranslationLanguage.code(forSystemLanguage: "sw-KE", among: codes))
    }

    /// Unset, mail is translated into the system's first language and the
    /// system's languages are read; choices are stored.
    func testSettingsDefaultsAndStorage() {
        let store: MemoryPreferences = MemoryPreferences()
        let targets: [String] = ["de", "en", "fr", "ru"]
        let fresh: TranslationSettings = TranslationSettings(store: store, targets: targets, systemLanguages: ["de-DE", "en-US", "sw"])
        XCTAssertEqual(fresh.targetLanguage, "de")
        XCTAssertEqual(fresh.readLanguages, ["de", "en"])

        fresh.targetLanguage = "en"
        fresh.addReadLanguage("ru")
        fresh.addReadLanguage("ru")
        fresh.removeReadLanguage("de")
        let again: TranslationSettings = TranslationSettings(store: store, targets: targets, systemLanguages: ["de-DE"])
        XCTAssertEqual(again.targetLanguage, "en")
        XCTAssertEqual(again.readLanguages, ["en", "ru"])
        XCTAssertTrue(again.reads("ru"))

        let none: TranslationSettings = TranslationSettings(store: MemoryPreferences(), targets: targets, systemLanguages: ["sw"])
        XCTAssertEqual(none.targetLanguage, "en")
        XCTAssertEqual(none.readLanguages, ["en"])
    }

    /// A message in another language is offered for translation, with the
    /// download it needs; one without a known language, or in the language
    /// mail is translated into, is not.
    func testReaderFindsWhatCanBeTranslated() async throws {
        let service: FakeMailService = service()
        let reader: ReaderModel = ReaderModel(service: service, translationTarget: { "en" })
        await reader.show(FakeMailService.row(id: 1, read: true), conversation: false)
        XCTAssertEqual(
            try message(reader).translatable,
            TranslatableMessage(language: "ru", downloadBytes: FakeMailService.translationModelBytes))
        let needed: TranslationNote? = TranslationNote(message: try message(reader), reads: { _ in false }, download: { _ in nil })
        XCTAssertEqual(needed?.state, .downloadNeeded(bytes: FakeMailService.translationModelBytes))
        XCTAssertNil(TranslationNote(message: try message(reader), reads: { $0 == "ru" }, download: { _ in nil }))
        let running: TranslationNote? = TranslationNote(
            message: try message(reader), reads: { _ in false },
            download: { _ in .running(doneBytes: 1, totalBytes: 2) })
        XCTAssertEqual(running?.state, .downloading(doneBytes: 1, totalBytes: 2))
        let failed: TranslationNote? = TranslationNote(message: try message(reader), reads: { _ in false }, download: { _ in .failed })
        XCTAssertEqual(failed?.state, .failed)

        await reader.show(FakeMailService.row(id: 2, read: true), conversation: false)
        XCTAssertNil(try message(reader).translatable)

        service.languagesByMessage = [2: "en"]
        await reader.show(FakeMailService.row(id: 2, read: true), conversation: false)
        XCTAssertNil(try message(reader).translatable, "mail in the target language")

        let off: ReaderModel = ReaderModel(service: service)
        await off.show(FakeMailService.row(id: 1, read: true), conversation: false)
        XCTAssertNil(try message(off).translatable, "a build that cannot translate")
    }

    /// Translate shows the translated document and subject; Show original
    /// goes back; loading remote content keeps the translation.
    func testReaderTranslatesAndGoesBack() async throws {
        let service: FakeMailService = service()
        service.installedTranslationModels = ["ru-en": 31_000_000]
        let reader: ReaderModel = ReaderModel(service: service, translationTarget: { "en" })
        await reader.show(FakeMailService.row(id: 1, read: true), conversation: false)
        XCTAssertEqual(try message(reader).translatable?.downloadBytes, 0)
        XCTAssertEqual(try message(reader).translation, .original)
        let original: String = try document(reader)

        try await reader.translate(1)
        XCTAssertEqual(try message(reader).translation, .translated(subject: "Translated subject"))
        XCTAssertEqual(try document(reader), "[ru>en]" + original)
        let shown: TranslationNote? = TranslationNote(message: try message(reader), reads: { _ in true }, download: { _ in nil })
        XCTAssertEqual(shown?.state, .translated, "a translated message keeps its note even once its language is read")

        try await reader.perform(.loadOnce, on: 1)
        XCTAssertEqual(try message(reader).translation, .translated(subject: "Translated subject"))
        XCTAssertTrue(try document(reader).hasPrefix("[ru>en]"))

        await reader.showOriginal(1)
        XCTAssertEqual(try message(reader).translation, .original)
        XCTAssertFalse(try document(reader).hasPrefix("[ru>en]"))
    }

    /// A translation that fails leaves the message as it was written and
    /// reports the error.
    func testFailedTranslationKeepsTheOriginal() async throws {
        let service: FakeMailService = service()
        let reader: ReaderModel = ReaderModel(service: service, translationTarget: { "en" })
        await reader.show(FakeMailService.row(id: 1, read: true), conversation: false)
        let original: String = try document(reader)
        do {
            try await reader.translate(1)
            XCTFail("the model is not downloaded")
        } catch {
            XCTAssertEqual(try message(reader).translation, .original)
            XCTAssertEqual(try document(reader), original)
            XCTAssertFalse(reader.translatedIDs.contains(1))
        }
    }

    /// The note's links through the window model: download, then translate;
    /// Never translate adds the language to the ones read; a failed
    /// download shows Failed until it is tried again.
    func testNoteActionsThroughTheWindowModel() async throws {
        let service: FakeMailService = service()
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        model.translation.settings.targetLanguage = "en"
        model.translation.settings.readLanguages = ["en"]
        let reader: ReaderModel = model.reader
        await reader.show(FakeMailService.row(id: 1, read: true), conversation: false)
        XCTAssertEqual(
            model.translationNote(for: try message(reader))?.state,
            .downloadNeeded(bytes: FakeMailService.translationModelBytes))
        XCTAssertNil(model.translatedSubject(in: reader))

        service.translationDownloadError = RimuError.Network(message: "offline")
        await model.translation(.downloadAndTranslate, messageID: 1, in: reader)
        XCTAssertEqual(model.translationNote(for: try message(reader))?.state, .failed)

        await model.translation(.tryAgain, messageID: 1, in: reader)
        XCTAssertEqual(model.translationNote(for: try message(reader))?.state, .translated)
        XCTAssertEqual(model.translatedSubject(in: reader), "Translated subject")
        XCTAssertEqual(model.translation.downloaded.map(\.code), ["ru"])

        await model.translation(.showOriginal, messageID: 1, in: reader)
        XCTAssertEqual(model.translationNote(for: try message(reader))?.state, .offered)
        XCTAssertNil(model.translatedSubject(in: reader))

        await model.translation(.neverTranslate, messageID: 1, in: reader)
        XCTAssertEqual(model.translation.settings.readLanguages, ["en", "ru"])
        XCTAssertNil(model.translationNote(for: try message(reader)))

        model.translation.settings.removeReadLanguage("ru")
        let language: DownloadedLanguage = try XCTUnwrap(model.translation.downloaded.first)
        await model.removeDownloadedLanguage(language)
        XCTAssertTrue(model.translation.downloaded.isEmpty)
        XCTAssertEqual(
            model.translationNote(for: try message(reader))?.state,
            .downloadNeeded(bytes: FakeMailService.translationModelBytes))
    }

    /// A cancelled download leaves no failure behind.
    func testCancelledDownload() async {
        let service: FakeMailService = service()
        let translation: TranslationModel = TranslationModel(service: service, preferences: MemoryPreferences())
        translation.settings.targetLanguage = "en"
        service.translationDownloadStops = true
        let done: Bool = await translation.download("ru", expectedBytes: 31_000_000)
        XCTAssertFalse(done)
        XCTAssertNil(translation.downloads["ru"])
        XCTAssertTrue(translation.downloaded.isEmpty)
    }

    /// A build without the engine shows no note and translates nothing.
    func testNoNoteWithoutTheEngine() async throws {
        let service: FakeMailService = service()
        service.translationIsBuilt = false
        let model: AppModel = await QuickReplyFixtures.makeModel(service)
        XCTAssertNil(model.translation.target)
        await model.reader.show(FakeMailService.row(id: 1, read: true), conversation: false)
        XCTAssertNil(model.translationNote(for: try message(model.reader)))
    }

    /// Downloaded models are listed by their language other than English,
    /// both directions as one row.
    func testDownloadedLanguagesAreGrouped() {
        let languages: [DownloadedLanguage] = TranslationModel.languages(of: [
            InstalledTranslationModel(from: "ru", to: "en", bytes: 31),
            InstalledTranslationModel(from: "en", to: "ru", bytes: 29),
            InstalledTranslationModel(from: "fr", to: "en", bytes: 30),
        ])
        XCTAssertEqual(languages.map(\.code), ["fr", "ru"])
        XCTAssertEqual(languages.map(\.bytes), [30, 60])
        XCTAssertEqual(languages.last?.models.count, 2)
    }

    /// The Settings menus: rows, the current value, and what a choice does.
    func testSettingsMenus() async {
        let model: AppModel = await QuickReplyFixtures.makeModel(service())
        model.translation.settings.targetLanguage = "en"
        model.translation.settings.readLanguages = ["en", "de"]
        XCTAssertEqual(model.generalMenuRows(.translateTo).map(\.title), ["English", "French", "German", "Russian"])
        XCTAssertEqual(model.generalMenuRows(.translateTo).map(\.isCurrent), [true, false, false, false])
        XCTAssertEqual(model.generalMenuRows(.addReadLanguage).map(\.title), ["French", "Russian"])

        model.toggleGeneralMenu(.addReadLanguage)
        model.chooseGeneralMenuRow(1)
        XCTAssertEqual(model.translation.settings.readLanguages, ["en", "de", "ru"])
        XCTAssertNil(model.settings.generalMenu)

        model.toggleGeneralMenu(.translateTo)
        model.chooseGeneralMenuRow(2)
        XCTAssertEqual(model.translation.settings.targetLanguage, "de")
    }

    /// "Add language" opens left-aligned over the row's lower edge and
    /// flips above the row when it would run past the pane; "Translate to"
    /// hangs 3 under its pop-up button, left edges aligned.
    func testMenuPlacement() {
        let row: CGRect = CGRect(x: 37, y: 277, width: 614, height: 38)
        let add: PopUpMenuPlacement = PopUpMenuPlacement(menu: .addReadLanguage)
        XCTAssertEqual(add.origin(row: row, rowCount: 30, paneHeight: 620), CGPoint(x: 44, y: 311))
        XCTAssertEqual(add.maxVisibleRows, 8)
        XCTAssertEqual(PopUpMenu.height(rowCount: 30, maxVisibleRows: 8, peek: add.peek), 246)
        XCTAssertEqual(PopUpMenu.height(rowCount: 3, maxVisibleRows: 8, peek: add.peek), 94)
        let low: CGRect = CGRect(x: 37, y: 500, width: 614, height: 38)
        XCTAssertEqual(add.origin(row: low, rowCount: 30, paneHeight: 620), CGPoint(x: 44, y: 504 - 246))

        let to: PopUpMenuPlacement = PopUpMenuPlacement(menu: .translateTo)
        let button: CGRect = CGRect(x: 36, y: 130, width: 83, height: 30)
        XCTAssertEqual(to.origin(row: button, rowCount: 4, paneHeight: 620), CGPoint(x: 36, y: 163))
        XCTAssertEqual(to.maxVisibleRows, 8)
        XCTAssertNil(PopUpMenuPlacement(menu: .undoSend).maxVisibleRows)
    }
}
