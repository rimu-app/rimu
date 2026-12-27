import AppKit
import Foundation
import RimuCore

/// Development snapshots only: the Figma "Compose, forward with HTML
/// original" sample (light 277:37584, dark 277:37648), a forward of a
/// styled, light-only HTML message with one inline image, shown in memory.
/// Never used in normal runs; nothing is saved or sent.
@MainActor
enum ForwardSnapshotSample {
    /// The forwarded message's sender.
    static let sender: String = "Northside Roasters"

    /// The forwarded message's date: November 30 of this year, 07:30 (Unix seconds).
    static var date: Int64? {
        let calendar: Calendar = Calendar.current
        let year: Int = calendar.component(.year, from: Date())
        return calendar.date(from: DateComponents(year: year, month: 11, day: 30, hour: 7, minute: 30))
            .map { Int64($0.timeIntervalSince1970) }
    }

    /// The sending account's signature in the frames signed at the very end.
    static let signature: String = "Gleb Vodovozov\nwork.example · +65 5550 0142"

    /// The inline image's content id.
    static let imageCID: String = "roast@northside.example"

    /// The quoted original as the core would hand it over: the HTML sent
    /// (with its "Forwarded message" header) and its plain-text counterpart.
    static let quoted: QuotedOriginal = QuotedOriginal(
        html: """
            <div>---------- Forwarded message ----------<br>From: Northside Roasters &lt;hello@northside.example&gt;<br>\
            Subject: The winter roast is here</div>
            <div style="font: 600 17px -apple-system; color: #15212C">The winter roast is here</div>
            <div style="font: 14px/22px -apple-system; color: #4D6071; margin-top: 10px">Dark chocolate, dried cherry and \
            a little smoke. We roast it for six weeks each winter, then it is gone until next year.</div>
            <img src="cid:roast%40northside.example" width="96" height="48" style="margin-top: 10px; border-radius: 6px">
            """,
        text: "---------- Forwarded message ----------\nThe winter roast is here\n")

    /// The document the card shows: the original without the header block,
    /// as the core's `renderQuoted` returns it.
    static let document: String = """
        <div style="font: 600 17px -apple-system; color: #15212C">The winter roast is here</div>
        <div style="font: 14px/22px -apple-system; color: #4D6071; margin-top: 10px">Dark chocolate, dried cherry and \
        a little smoke. We roast it for six weeks each winter, then it is gone until next year.</div>
        <img src="rimu-cid:roast%40northside.example" width="96" height="48" style="margin-top: 10px; border-radius: 6px">
        """

    /// Open a compose window with the sample forward (To Anna Petrova, the
    /// frame's subject and text, one PDF attached) and its original
    /// rendered as light-only HTML, so the card is on paper in a dark appearance.
    ///
    /// - Parameters:
    ///   - model: The window model.
    ///   - signedAtEnd: Whether to show the Figma "Compose, forward with
    ///     signature checkbox in the bottom bar on, signature shown" frame
    ///     (570:72160) instead: the sending account is first set, in the
    ///     data directory (use a copy), to sign forwards at the very end, and
    ///     the text has no signature, so the signature shows under the card.
    ///   - addsSignature: With `signedAtEnd`, whether "Add signature" is
    ///     ticked; unticked is the frame "… in the bottom bar off" (570:72221).
    static func openCompose(in model: AppModel, signedAtEnd: Bool = false, addsSignature: Bool = true) async {
        let before: Set<UUID> = Set(model.compose.models.keys)
        if signedAtEnd, let account = model.composeAccount {
            _ = await model.updateAccount(account.id, displayName: account.displayName, signature: signature)
            await model.changeSignatureChoices(of: account.id) { choices in
                choices.onForwards = true
                choices.position = .atEnd
            }
        }
        model.composeNew()
        guard let compose = model.compose.models.first(where: { !before.contains($0.key) })?.value else {
            return
        }
        compose.isSample = true
        var draft: ComposeDraft = compose.draft
        draft.to = "Anna Petrova <anna@example.com>, "
        draft.subject = "Fwd: The winter roast is here"
        draft.markdown = signedAtEnd ? "Hi Anna,\n\nForwarding the winter roast offer." : "Hi Anna,\n\nForwarding the winter roast offer.\n\nGleb"
        draft.quoted = quoted
        if signedAtEnd {
            draft.addsSignature = addsSignature
        }
        draft.attachments = [
            ComposeAttachment(filename: "winter-roast.pdf", mime: "application/pdf", data: Data(count: 188_416)),
            ComposeAttachment(filename: "roast.png", mime: "image/png", data: swatch(), inlineCid: imageCID),
        ]
        compose.draft = draft
        if signedAtEnd {
            // The frames' "Saved 09:51" at the right end of the title bar.
            compose.lastSavedAt = Calendar.current.date(bySettingHour: 9, minute: 51, second: 0, of: Date())
        }
        compose.quotedRendering = QuotedRendering(
            html: quoted.html,
            rendered: QuotedDocument(document: document, needsLightPaper: true, kind: .forwarded, sender: sender, date: date))
    }

    /// A small roast-brown picture for the inline image.
    ///
    /// - Returns: PNG data (empty if it could not be drawn).
    private static func swatch() -> Data {
        let size: NSSize = NSSize(width: 96, height: 48)
        let image: NSImage = NSImage(size: size, flipped: false) { rect in
            NSColor(red: 0.36, green: 0.22, blue: 0.14, alpha: 1).setFill()
            rect.fill()
            return true
        }
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else {
            return Data()
        }
        return bitmap.representation(using: .png, properties: [:]) ?? Data()
    }
}
