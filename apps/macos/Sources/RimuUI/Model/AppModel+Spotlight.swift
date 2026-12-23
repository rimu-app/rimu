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
        guard let messageID = SystemSearchIdentifier.messageID(from: identifier) else {
            return
        }
        environment.activateApp()
        let mark: OpeningMark = markOpening()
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
            return
        }
        let tab: MailTab = MailTab(
            row: row, service: service, shownQuotes: { [general] in general.shownQuotes },
            translationTarget: { [translation] in translation.target },
            alwaysTranslated: { [translation] in translation.settings.alwaysLanguages },
            simplifies: { [simplified] in simplified.isSimplified($0) })
        tabs.append(tab)
        await markExpandedRead(await tab.load(row, expanding: messageID), in: tab.reader)
    }
}
