import Foundation
import RimuCore

/// Where a command that takes conversations away was given: a mail tab or
/// message window that showed one of them, or the mailbox tab with the list
/// it showed. The command can end long after that, once a folder was created
/// or the store answered. It closes what it was given in and nothing else,
/// and takes its rows out of that list only: another one may still have them.
struct CommandPlace: Equatable {
    /// The tab or window; `nil` for the mailbox tab.
    let tab: MailTab?
    /// What the mailbox tab's list showed.
    let source: ListSource
    /// The tab's `MailTab.reopenings` then.
    private let reopenings: Int

    /// Note where a command is given.
    ///
    /// - Parameters:
    ///   - tab: The tab or window; `nil` for the mailbox tab.
    ///   - source: What the mailbox tab's list shows.
    @MainActor
    init(tab: MailTab?, source: ListSource) {
        self.tab = tab
        self.source = source
        reopenings = tab?.reopenings ?? 0
    }

    /// The tab or window to close once the command has ended: `nil` when its
    /// conversation was opened again meanwhile, which is a later choice.
    @MainActor var tabToClose: MailTab? {
        tab?.reopenings == reopenings ? tab : nil
    }

    /// Whether two commands were given in the same place.
    ///
    /// - Parameters:
    ///   - left: One place.
    ///   - right: The other.
    /// - Returns: `true` for the same tab, opened again equally often, or the mailbox tab, with the same list.
    static func == (left: CommandPlace, right: CommandPlace) -> Bool {
        left.tab === right.tab && left.source == right.source && left.reopenings == right.reopenings
    }
}

extension AppModel {
    /// Where a command for some conversations is given now.
    ///
    /// - Parameter rows: The conversations.
    /// - Returns: The tab or window in front when it shows one of them, else the mailbox tab.
    func commandPlace(for rows: [MessageRow]) -> CommandPlace {
        CommandPlace(
            tab: detached.flatMap { tab in rows.contains { $0.threadId == tab.threadID } ? tab : nil }, source: list.source)
    }

    /// Whether a command that has ended can take its rows out of the list
    /// itself: it was given in the mailbox tab, and the list shows the same
    /// still. Otherwise the list is read again, which tells what it has now.
    ///
    /// - Parameter place: Where the command was given.
    /// - Returns: `false` when the list has to be read again.
    func isInList(_ place: CommandPlace) -> Bool {
        place.tab == nil && place.source == list.source
    }
}
