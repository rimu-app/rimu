import Foundation

/// The saves, closes, discards and sends of an editor that have begun and not
/// ended. Each is noted before its first wait, and the app told (`onWorkBegun`):
/// when the draft's account is removed meanwhile, the core may have deleted
/// what it stored before the editor hears that it was stored.
extension ComposeModel {
    /// What an editor does that takes a while.
    enum Work {
        /// It writes or deletes its saved draft.
        case saving
        /// It hands its message to the Outbox.
        case sending
    }

    /// Note work that begins. Ended with `endWork`.
    ///
    /// - Parameter work: What it is.
    func beginWork(_ work: Work) {
        switch work {
        case .saving:
            savesUnderWay += 1
        case .sending:
            sendsUnderWay += 1
        }
        onWorkBegun?(self)
    }

    /// The work is over, whatever came of it.
    ///
    /// - Parameter work: What it was.
    func endWork(_ work: Work) {
        switch work {
        case .saving:
            savesUnderWay -= 1
        case .sending:
            sendsUnderWay -= 1
        }
    }

    /// Whether anything is under way.
    var hasWorkUnderWay: Bool {
        savesUnderWay > 0 || sendsUnderWay > 0
    }

    /// Whether Send was pressed and has not ended, also while the message is still being checked.
    var isBeingSent: Bool {
        sendsUnderWay > 0
    }

    /// Whether what is under way is about something its saved draft does not
    /// hold yet, as far as the editor knows. Not the closing of a draft that
    /// was only read.
    var isStoring: Bool {
        sendsUnderWay > 0 || savingInAccount != nil || (savesUnderWay > 0 && holdsUnsaved)
    }

    /// The accounts the draft may be stored in, or will be: the one chosen in
    /// the editor, the one its saved draft was in as far as the editor knows,
    /// and the one a save writes to right now.
    var accountsConcerned: Set<Int64> {
        Set([draft.accountID, savedContent?.accountID, savingInAccount].compactMap { $0 })
    }

    /// Wait until nothing is under way.
    func workFinished() async {
        while hasWorkUnderWay {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}
