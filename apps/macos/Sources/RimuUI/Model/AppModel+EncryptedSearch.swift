import Foundation
import RimuCore

/// The choice to search encrypted mail (Settings › General).
extension AppModel {
    /// The preference with a choice the core may not have yet: it is made in
    /// a moment, and the core can be busy with the one before for long. A
    /// quit in between loses nothing, as the next launch gives it to the core.
    static let searchChoiceToWriteKey: String = "encryption.searchChoiceToWrite"
    /// The longest a launch waits for a choice to stop the search that the last run did not write.
    static let searchChoiceLaunchTimeout: Duration = .seconds(2)

    /// The "Search encrypted mail" checkbox: store the choice; the core
    /// lists and indexes encrypted mail by what is inside (on) or forgets
    /// what was inside (off), in the background. Choices reach the core one
    /// after the other, in the order they were made.
    ///
    /// - Parameter on: The choice.
    public func setSearchEncryptedMail(_ on: Bool) {
        environment.preferences.set(on, forKey: Self.searchChoiceToWriteKey)
        encryption.searchesEncryptedMail = on
        encryption.wasSearchTurnedOff = encryption.wasSearchTurnedOff || !on
        encryption.searchChoiceRevision += 1
        encryption.waitingSearchChoice = on
        guard encryption.searchChoiceWriter == nil else {
            return
        }
        encryption.searchChoiceWriter = Task { [weak self] in await self?.writeSearchChoices() }
    }

    /// At launch, before any mail is shown: give the core the choice the last
    /// run ended too early for. Waits for one that stops the search, but not
    /// until all mail is listed again: the core follows it from the start.
    func writeSearchChoiceOfLastRun() async {
        guard let choice = environment.preferences.object(forKey: Self.searchChoiceToWriteKey) as? Bool else {
            return
        }
        setSearchEncryptedMail(choice)
        if !choice, let writer = encryption.searchChoiceWriter {
            _ = await Deadline.wait(for: writer, timeout: Self.searchChoiceLaunchTimeout)
        }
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
        environment.preferences.set(nil, forKey: Self.searchChoiceToWriteKey)
        encryption.searchChoiceRevision += 1
        encryption.searchChoiceWriter = nil
        if isListedAnew {
            await refreshAfterChange()
        }
    }
}
