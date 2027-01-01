import Foundation
import RimuCore

/// The choice to search encrypted mail (Settings › General).
extension AppModel {
    /// The "Search encrypted mail" checkbox: store the choice; the core
    /// lists and indexes encrypted mail by what is inside (on) or forgets
    /// what was inside (off), in the background. Choices reach the core one
    /// after the other, in the order they were made.
    ///
    /// - Parameter on: The choice.
    public func setSearchEncryptedMail(_ on: Bool) {
        encryption.searchesEncryptedMail = on
        encryption.searchChoiceRevision += 1
        encryption.waitingSearchChoice = on
        guard encryption.searchChoiceWriter == nil else {
            return
        }
        encryption.searchChoiceWriter = Task { [weak self] in await self?.writeSearchChoices() }
    }

    /// Give the core the waiting choice, and then the newest one made
    /// meanwhile, until none waits; those in between are left out. When the
    /// last one fails, a notice says so and the checkbox shows what the core
    /// has. Once the search is off, the Activity log forgets the subjects it
    /// may have from inside encrypted mail. Lists are read again once at the
    /// end, if they changed.
    private func writeSearchChoices() async {
        let service: MailService = self.service
        var written: Bool?
        var isListedAnew: Bool = false
        while let choice = encryption.waitingSearchChoice {
            encryption.waitingSearchChoice = nil
            guard choice != written else {
                continue
            }
            var stored: Bool = choice
            do {
                let changed: UInt64 = try await Background.run { try service.setSearchEncryptedMail(on: choice) }
                written = choice
                isListedAnew = isListedAnew || changed > 0
            } catch {
                // The core can fail before or after it stored the choice.
                stored = await Background.value { service.searchEncryptedMail() }
                written = nil
                isListedAnew = isListedAnew || stored == choice
                if encryption.waitingSearchChoice == nil {
                    encryption.searchesEncryptedMail = stored
                    notice = "Could not change the setting: \(ErrorText.describe(error))"
                }
            }
            if !stored {
                await activity.forgetLostUndoSubjects()
            }
        }
        encryption.searchChoiceRevision += 1
        encryption.searchChoiceWriter = nil
        if isListedAnew {
            await refreshAfterChange()
        }
    }
}
