import AppKit
import SwiftUI

/// Who an avatar stands for.
struct AvatarSender: Equatable, Sendable {
    /// The display name, if any.
    let name: String?
    /// The address, if any.
    let email: String?
    /// Whether it is one of the user's own addresses (never a logo; nothing
    /// about the user is looked up).
    var isOwn: Bool = false
    /// The message that shows the sender; without one there is never a logo.
    var proof: SenderLogoStore.Proof?

    /// The coloured avatar's letters (`AvatarInitials.of`).
    var initials: String {
        AvatarInitials.of(name: name, email: email)
    }

    /// The colour picked from the address (the name when there is none).
    var color: AvatarColor {
        let key: String = email.flatMap { $0.isEmpty ? nil : $0 } ?? name ?? ""
        return AvatarColor.picked(for: key)
    }
}

/// The one avatar view of the app (Figma "Avatar" and "Avatar logo"), at the
/// sizes of "Avatars · colours": 32 (list row, open message), 24 (collapsed
/// message) and 22 (folded earlier messages).
///
/// - `.colored`: the initials (Medium, 11 at 32 and scaled with the size,
///   tracking 0.06 scaled) in avatar/<colour>-fg on avatar/<colour>-bg; with
///   a logo store whose logos are on, a company sender's logo replaces them once it is known
///   and the account's provider vouches for the message's sender:
///   18 pt (at 32) with radius 4, centred in a bg/surface circle with a 1 pt
///   border/subtle edge inside.
/// - `.plain`: the look from before sender avatars, used while they are off:
///   the given letters in text/secondary on bg/inset (tracking 0.06 only at 32).
struct SenderAvatar: View {
    /// How the avatar is drawn.
    enum Style: Equatable {
        /// The plain inset avatar with these letters.
        case plain(String)
        /// Initials on the sender's colour, or the company logo.
        case colored
    }

    /// Who it stands for.
    let sender: AvatarSender
    /// The diameter in points.
    let size: CGFloat
    /// How it is drawn.
    var style: Style = .colored
    /// Where logos come from; `nil` draws initials only.
    var logos: SenderLogoStore?

    /// The circle.
    var body: some View {
        switch style {
        case .plain(let letters):
            initials(letters, foreground: Palette.textSecondary, background: Palette.inset, tracking: size == 32 ? 0.06 : 0)
        case .colored:
            colored
        }
    }

    /// The logo when one is known, else the coloured initials (and a lookup).
    @ViewBuilder
    private var colored: some View {
        if let logos, logos.isEnabled(), !sender.isOwn, let email = sender.email, let proof = sender.proof,
            let domain = logos.domain(forEmail: email)
        {
            Group {
                if let image = logos.image(for: domain, provenBy: proof) {
                    logo(image)
                } else {
                    coloredInitials
                }
            }
            .task(id: "\(domain) \(proof) \(logos.generation)") {
                await logos.load(domain, provenBy: proof)
            }
        } else {
            coloredInitials
        }
    }

    /// The sender's initials on their colour.
    private var coloredInitials: some View {
        let color: AvatarColor = sender.color
        return initials(sender.initials, foreground: color.foreground, background: color.background, tracking: 0.06 * scale)
    }

    /// The size relative to the 32 pt avatar.
    private var scale: CGFloat {
        size / 32
    }

    /// Letters centred on a filled circle.
    ///
    /// - Parameters:
    ///   - letters: The initials.
    ///   - foreground: The letters' colour.
    ///   - background: The circle's fill.
    ///   - tracking: The letter spacing.
    /// - Returns: The circle.
    private func initials(_ letters: String, foreground: Color, background: Color, tracking: CGFloat) -> some View {
        Text(letters)
            .font(.system(size: 11 * scale, weight: .medium))
            .tracking(tracking)
            .foregroundStyle(foreground)
            .frame(width: size, height: size)
            .background(background, in: Circle())
            .accessibilityHidden(true)
    }

    /// A logo in the bg/surface circle with its border/subtle edge.
    ///
    /// - Parameter image: The decoded logo.
    /// - Returns: The circle.
    private func logo(_ image: NSImage) -> some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: 18 * scale, height: 18 * scale)
            .clipShape(RoundedRectangle(cornerRadius: 4 * scale, style: .continuous))
            .frame(width: size, height: size)
            .background(Palette.surface, in: Circle())
            .overlay(Circle().strokeBorder(Palette.borderSubtle, lineWidth: 1))
            .accessibilityHidden(true)
    }
}
