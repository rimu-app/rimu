import Foundation

/// Settings › General › "Warn about missing attachments" and the drafts it governs.
extension AppModel {
    /// Give a new draft's missing attachment warning the app's setting and
    /// check its text after the debounce (a draft opened with the word
    /// already in it shows the line), and give its Templates menu the
    /// app's part of "Save as Template…" and "Edit Templates…".
    ///
    /// - Parameter model: The new draft (a compose window's or a quick reply's).
    func wireAttachmentWarning(_ model: ComposeModel) {
        model.attachmentWarning.isEnabled = { [weak self] in
            self?.general.warnsAboutMissingAttachments ?? true
        }
        model.checkAttachmentsSoon()
        model.templates.onSaveAs = { [weak self] prefill in self?.saveAsTemplate(prefill) }
        model.templates.onEdit = { [weak self] in self?.showTemplatesSettings() }
    }

    /// Turn the missing attachment warning on or off. Off hides its line in
    /// every draft at once and ends the refusals for it (one for an
    /// unfilled field stays); on checks the open drafts again.
    ///
    /// - Parameter on: The wanted state.
    public func setWarnsAboutMissingAttachments(_ on: Bool) {
        general.warnsAboutMissingAttachments = on
        for draft: ComposeModel in openDrafts {
            if on {
                draft.checkAttachmentsSoon()
            } else {
                draft.attachmentWarning.endAttachmentRefusal()
            }
        }
    }

    /// The drafts being written: compose windows and the quick replies of
    /// the mailbox tab, every mail tab and every message window.
    var openDrafts: [ComposeModel] {
        let readers: [ReaderModel] = [reader] + conversationTabs.map(\.reader)
        return Array(compose.models.values) + readers.compactMap { $0.quickReply?.compose }
    }
}
