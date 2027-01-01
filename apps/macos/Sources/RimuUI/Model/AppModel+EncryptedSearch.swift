import Foundation
import RimuCore

/// The choice to search encrypted mail (Settings › General).
extension AppModel {
    /// How often it is looked whether the core has stored a choice.
    private static let searchChoiceCheckInterval: Duration = .milliseconds(20)

    /// The "Search encrypted mail" checkbox: store the choice; the core
    /// lists and indexes encrypted mail by what is inside (on) or forgets
    /// what was inside (off), in the background. Choices reach the core one
    /// after the other, in the order they were made. That can take long, so
    /// turning it off is noted apart too (`PendingSearchOptOut`): a quit
    /// before the core has it loses nothing, as the next launch hands it over.
    ///
    /// - Parameter on: The choice.
    public func setSearchEncryptedMail(_ on: Bool) {
        if on {
            do {
                try pendingSearchOptOut.clear()
            } catch {
                // The next launch would turn it off again.
                notice = "Could not change the setting: \(ErrorText.describe(error))"
            }
        } else {
            // Without the note the core is given the choice all the same.
            try? pendingSearchOptOut.note()
        }
        encryption.searchesEncryptedMail = on
        encryption.wasSearchTurnedOff = encryption.wasSearchTurnedOff || !on
        encryption.searchChoiceRevision += 1
        encryption.waitingSearchChoice = on
        guard encryption.searchChoiceWriter == nil else {
            return
        }
        encryption.searchChoiceWriter = Task { [weak self] in await self?.writeSearchChoices() }
    }

    /// At launch, before any mail is shown: turn the search off when the last
    /// run ended too early for that, or could not store it. Waits until it is
    /// stored or failed, so that no list is read before; it does not wait
    /// until all mail is listed again, which comes after.
    func writeSearchChoiceOfLastRun() async {
        guard pendingSearchOptOut.isNoted else {
            return
        }
        setSearchEncryptedMail(false)
        await searchChoiceStored()
    }

    /// Wait until the core has stored the newest choice, or has failed to.
    func searchChoiceStored() async {
        let service: MailService = self.service
        while encryption.searchChoiceWriter != nil,
            await Background.value({ try? service.storedSearchEncryptedMail() }) != encryption.searchesEncryptedMail
        {
            try? await Task.sleep(for: Self.searchChoiceCheckInterval)
        }
    }

    /// Give the core the waiting choice, and then the newest one made
    /// meanwhile, until none waits; those in between are left out. When the
    /// last one fails, a notice says so and the checkbox shows what the core
    /// has; one to stop the search is then tried again at the next launch,
    /// unless another is made before. Once the search is off, the Activity log forgets the subjects it
    /// may have from inside encrypted mail. Lists are read again once at the
    /// end, if they changed.
    private func writeSearchChoices() async {
        let service: MailService = self.service
        var written: Bool?
        var isListedAnew: Bool = false
        var isStillOn: Bool = false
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
            isStillOn = stored && !choice
            if !stored {
                await activity.forgetLostUndoSubjects()
            }
        }
        if !isStillOn {
            // One that stays says what the core has stored.
            try? pendingSearchOptOut.clear()
        }
        encryption.searchChoiceRevision += 1
        encryption.searchChoiceWriter = nil
        if isListedAnew {
            await refreshAfterChange()
        }
    }
}
