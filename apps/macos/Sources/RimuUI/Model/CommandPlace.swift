import Foundation
import RimuCore

/// Where a command that takes conversations away was given: a mail tab or
/// message window that showed one of them, or the mailbox tab. The command
/// can end long after that, once a folder was created or the store
/// answered, and closes what it was given in and nothing else.
struct CommandPlace: Equatable {
    /// The tab or window; `nil` for the mailbox tab.
    let tab: MailTab?
    /// The tab's `MailTab.reopenings` then.
    private let reopenings: Int

    /// Note where a command is given.
    ///
    /// - Parameter tab: The tab or window; `nil` for the mailbox tab.
    @MainActor
    init(tab: MailTab?) {
        self.tab = tab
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
    /// - Returns: `true` for the same tab, opened again equally often, or the mailbox tab.
    static func == (left: CommandPlace, right: CommandPlace) -> Bool {
        left.tab === right.tab && left.reopenings == right.reopenings
    }
}

extension AppModel {
    /// Where a command for some conversations is given now.
    ///
    /// - Parameter rows: The conversations.
    /// - Returns: The tab or window in front when it shows one of them, else the mailbox tab.
    func commandPlace(for rows: [MessageRow]) -> CommandPlace {
        CommandPlace(tab: detached.flatMap { tab in rows.contains { $0.threadId == tab.threadID } ? tab : nil })
    }
}
