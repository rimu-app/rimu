import Foundation
import RimuCore

/// Development aid for `RIMU_SNAPSHOT_ZEN=<state>`: a reply or forward in
/// Zen (Figma "65", 731:197 and 731:265), in memory only; nothing is saved
/// or sent.
@MainActor
enum ZenSnapshotSample {
    /// The states that can be shown.
    enum State: String, CaseIterable {
        /// A reply, its original closed.
        case reply
        /// The same with the original open.
        case replyOpen = "reply-open"
        /// A forward to nobody yet.
        case forward
        /// The same with somebody in its To line.
        case forwardFilled = "forward-filled"
        /// A reply to encrypted mail, whose original was left out.
        case encrypted
    }

    /// The message the reply answers, as the core hands it over.
    private static let quoted: QuotedOriginal = QuotedOriginal(
        html: """
            <div>Anna Petrova wrote:</div><br>
            <!--rimu-original-->
            <blockquote type="cite">
            <p>Hi Gleb,</p>
            <p>Kindly assist in providing the breakdown of Nov 2026 capitalisation of manpower costs for intangible \
            assets in the table below.</p>
            </blockquote>
            """,
        text: "Anna Petrova wrote:\n\n> Hi Gleb,")

    /// Open a compose window in a state.
    ///
    /// - Parameters:
    ///   - state: The state.
    ///   - model: The window model.
    static func show(_ state: State, in model: AppModel) async {
        let before: Set<UUID> = Set(model.compose.models.keys)
        switch state {
        case .reply, .replyOpen, .encrypted:
            model.composeNew()
        case .forward, .forwardFilled:
            await ForwardSnapshotSample.openCompose(in: model)
        }
        guard let compose = model.compose.models.first(where: { !before.contains($0.key) })?.value else {
            return
        }
        compose.isSample = true
        var draft: ComposeDraft = compose.draft
        switch state {
        case .reply, .replyOpen:
            draft.to = "Anna Petrova <anna@petrova.example>, "
            draft.subject = "Re: Nov 2026 capitalisation breakdown"
            draft.markdown = "Hi Anna,\n\nBoth lines are right. One change: the 4G Pod is 20% this month, not 0%.\n\nGleb"
            draft.quoted = quoted
            await render(in: compose, service: model.service)
        case .encrypted:
            draft.to = "Anna Petrova <anna@petrova.example>, "
            draft.subject = "Re: Encrypted message"
            draft.markdown = "Hi Anna,\n\nThat works for us.\n\nGleb"
            draft.answersEncrypted = true
        case .forward, .forwardFilled:
            draft.to = ""
            draft.markdown = ""
            compose.forwardOf = 1
        }
        // After the rendering, so the window does not make its own without the sender.
        compose.draft = draft
        compose.setZen(true)
        compose.isZenOriginalOpen = state == .replyOpen
        if state == .forwardFilled {
            compose.setAddresses(.to, "Mira Chen <mira@example.com>, ")
        }
    }

    /// Render the answered message, from Anna Petrova on November 30.
    ///
    /// - Parameters:
    ///   - compose: The reply.
    ///   - service: The core.
    private static func render(in compose: ComposeModel, service: MailService) async {
        let html: String = quoted.html
        let made: QuotedDocument? = try? await Background.run { try service.renderQuoted(html: html, forwardOf: nil) }
        guard var rendered = made else {
            return
        }
        rendered.sender = "Anna Petrova"
        rendered.date = ForwardSnapshotSample.date
        compose.quotedRendering = QuotedRendering(html: html, rendered: rendered)
    }
}
