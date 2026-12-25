import Foundation
import RimuCore

/// Spotlight: the preference and opening a picked result.
extension AppModel {
    /// What shows when a picked Spotlight result is no longer stored.
    public static let spotlightMessageGone: String = "That message is no longer in Rimu."

    /// Turn "Show mail in Spotlight" on or off. Off removes Rimu's entries
    /// from Spotlight; on lists the stored mail again in the background.
    ///
    /// - Parameter on: The wanted state.
    public func setShowsMailInSpotlight(_ on: Bool) {
        general.showsMailInSpotlight = on
        spotlight.schedule()
    }

    /// Open the conversation of a result picked in Spotlight in a mail tab
    /// (or show the tab that already has it), with that message expanded and
    /// marked read. Nothing opens when something else was chosen while the
    /// message was looked up: a conversation, a tab, or a message with
    /// `n`/`p` or a click.
    ///
    /// - Parameter identifier: The picked item's identifier.
    public func openSpotlightItem(_ identifier: String) async {
        await startOpeningSpotlightItem(identifier).value
    }

    /// Carry out `openSpotlightItem` when the result is picked: commands
    /// given from now on are about its conversation, and wait for it.
    ///
    /// - Parameter identifier: The picked item's identifier.
    /// - Returns: The task.
    @discardableResult
    func startOpeningSpotlightItem(_ identifier: String) -> Task<Void, Never> {
        guard let messageID = SystemSearchIdentifier.messageID(from: identifier) else {
            return Task {}
        }
        environment.activateApp()
        let mark: SpotlightMark = markPick()
        return startChanging(.place) { await self.openPicked(messageID, since: mark) }
    }

    /// Look a picked message up and open its conversation.
    ///
    /// - Parameters:
    ///   - messageID: The message.
    ///   - mark: What was chosen when it was picked.
    private func openPicked(_ messageID: UInt64, since mark: SpotlightMark) async {
        let service: MailService = self.service
        let found: MessageRow? = try? await Background.run { try service.messageRow(messageId: messageID) }
        guard isLatestChoice(mark) else {
            return
        }
        guard let row = found else {
            notice = Self.spotlightMessageGone
            // A stale entry: let the feed catch up with the store.
            spotlight.schedule()
            return
        }
        notice = nil
        // An open palette is about the message that was in front.
        palette.close()
        if let existing = tabs.tab(forThread: row.threadId) {
            tabs.activate(existing)
            await openAgain(existing, from: row, expanding: messageID)
            runningTurn?.arrive()
            return
        }
        let tab: MailTab = MailTab(
            row: row, service: service, shownQuotes: { [general] in general.shownQuotes },
            translationTarget: { [translation] in translation.target },
            alwaysTranslated: { [translation] in translation.settings.alwaysLanguages },
            simplifies: { [simplified] in simplified.isSimplified($0) })
        tabs.append(tab)
        let load: ReaderLoad = tab.reader.beginShow(row, conversation: true, expanding: messageID)
        // The tab is about the conversation from here on.
        runningTurn?.arrive()
        await markExpandedRead(await tab.reader.finishShow(load), in: tab.reader)
    }
}
