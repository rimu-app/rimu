import Foundation
import RimuCore

/// Development aid for `RIMU_SNAPSHOT_ENCRYPTED_ORIGINAL=<state>`: an
/// answer to encrypted mail (Figma 650:86234 light, 650:87045 dark), in
/// memory only. `compose` and `compose-included` open a compose window with
/// the original left out and in; `quick` and `quick-included` show the same
/// in the open conversation's quick reply (open one first with
/// `RIMU_SNAPSHOT_KEYS=j`).
@MainActor
enum EncryptedOriginalSnapshotSample {
    /// The states that can be shown.
    enum State: String, CaseIterable {
        /// A compose window without the original.
        case compose
        /// A compose window with it.
        case composeIncluded = "compose-included"
        /// A quick reply without the original.
        case quick
        /// A quick reply with it.
        case quickIncluded = "quick-included"
    }

    /// An original as the core hands it over for a reply.
    private static let quoted: QuotedOriginal = QuotedOriginal(
        html: "<div>Anna Petrova wrote:</div><br>\n<!--rimu-original-->\n"
            + "<blockquote type=\"cite\">\n<p>The offer is 4,200 euros.</p>\n</blockquote>",
        text: "Anna Petrova wrote:\n\n> The offer is 4,200 euros.")

    /// Show a state.
    ///
    /// - Parameters:
    ///   - state: The state.
    ///   - model: The window model.
    static func show(_ state: State, in model: AppModel) async {
        switch state {
        case .compose, .composeIncluded:
            let before: Set<UUID> = Set(model.compose.models.keys)
            model.composeNew()
            guard let compose = model.compose.models.first(where: { !before.contains($0.key) })?.value else {
                return
            }
            var draft: ComposeDraft = compose.draft
            draft.to = "Anna Petrova <anna@petrova.studio>, "
            draft.markdown = "Hi Anna,\n\nThat works for us. Shall we start on Monday?\n\nGleb"
            if state == .composeIncluded {
                let service: MailService = model.service
                let html: String = quoted.html
                let made: QuotedDocument? = try? await Background.run { try service.renderQuoted(html: html, forwardOf: nil) }
                guard var rendered = made else {
                    return
                }
                let today: Date? = Calendar.current.date(bySettingHour: 9, minute: 42, second: 0, of: Date())
                rendered.sender = "Anna Petrova"
                rendered.date = today.map { Int64($0.timeIntervalSince1970) }
                compose.quotedRendering = QuotedRendering(html: html, rendered: rendered)
            }
            // After the rendering, so the window does not make its own without the sender.
            compose.draft = answering(draft, included: state == .composeIncluded)
        case .quick, .quickIncluded:
            await model.openQuickReply(.reply)
            guard let quick = model.activeReader.quickReply else {
                return
            }
            quick.setUserText("That works for us. Shall we start on Monday?")
            quick.compose.draft = answering(quick.compose.draft, included: state == .quickIncluded)
        }
    }

    /// A draft as an answer to encrypted mail.
    ///
    /// - Parameters:
    ///   - draft: The draft.
    ///   - included: Whether the original is in it.
    /// - Returns: The changed draft.
    private static func answering(_ draft: ComposeDraft, included: Bool) -> ComposeDraft {
        var draft: ComposeDraft = draft
        draft.answersEncrypted = true
        draft.subject = included ? "Re: Offer for the studio" : "Re: Encrypted message"
        draft.quoted = included ? quoted : nil
        return draft
    }
}
