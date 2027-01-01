import RimuCore
import SwiftUI

/// Whose keys a message is encrypted to (Figma "71 · Sending encrypted
/// mail", "Lock popover"): 352 wide, bg/elevated, a 1 pt border/subtle,
/// radius 10, padding 6; "ENCRYPTED · PGP" or "ENCRYPTED · S/MIME", then a
/// row for each person (padding 6/10, 2 apart): the name (Body, filling) with
/// where the key came from at the right (Caption), and under it the key's
/// fingerprint or the certificate's issuer and end (Caption, text/tertiary).
/// Given less height than that the rows scroll under the heading.
struct EncryptionKeysPopover: View {
    /// How the message is encrypted.
    let kind: EncryptionKind
    /// The people in To and Cc.
    let people: [RecipientCheck]
    /// What a person is called, by address.
    let name: (String) -> String

    /// The width.
    static var width: CGFloat { Metrics.scaled(352) }
    /// The least height that is of use: the heading and one person.
    nonisolated static var leastHeight: CGFloat { Metrics.scaled(14) + 10 + Metrics.scaled(18) + 2 + Metrics.scaled(14) + 12 + 14 }

    /// The card.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            NotePopoverHeading(title: OutgoingEncryptionText.title(kind))
            FittingScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(people, id: \.address) { person in
                        row(person)
                    }
                }
            }
        }
        .padding(7)
        .frame(width: Self.width, alignment: .leading)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .compositingGroup()
        .popoverShadow()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(OutgoingEncryptionText.encrypted)
    }

    /// One person's row.
    ///
    /// - Parameter person: The person.
    /// - Returns: The row.
    private func row(_ person: RecipientCheck) -> some View {
        let note: RecipientKeyNote = RecipientKeyNote(person.key)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(name(person.address))
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: Metrics.scaled(18))
                caption(note.origin, color: note.tone.color)
                    .fixedSize()
            }
            if let detail = note.detail {
                caption(detail, color: Palette.textTertiary)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .help(person.address)
        .accessibilityElement(children: .combine)
    }

    /// A line in Caption.
    ///
    /// - Parameters:
    ///   - text: The text.
    ///   - color: Its colour.
    /// - Returns: The line, 14 high.
    private func caption(_ text: String, color: Color) -> some View {
        Text(text)
            .font(Typography.caption)
            .tracking(Typography.captionTracking)
            .foregroundStyle(color)
            .lineLimit(1)
            .frame(height: Metrics.scaled(14))
    }
}

/// What the popover says of one person's key.
struct RecipientKeyNote: Equatable {
    /// The colour of the words at the right.
    enum Tone: Equatable {
        /// text/tertiary: where the key came from.
        case plain
        /// status/warning: another key than before.
        case changed
        /// status/danger: no key that can be used.
        case missing

        /// The colour.
        var color: Color {
            switch self {
            case .plain: return Palette.textTertiary
            case .changed: return Palette.warning
            case .missing: return Palette.danger
            }
        }
    }

    /// The words at the right: "From mail · 12 Nov", "New key · 28 Dec", "No key".
    let origin: String
    /// Their colour.
    let tone: Tone
    /// The second line: a fingerprint in groups of four, or "Sectigo · until 3 Mar 2027".
    let detail: String?

    /// Write what is known of a key.
    ///
    /// - Parameters:
    ///   - key: The key, or why there is none.
    ///   - now: The current time: a date of another year has its year.
    init(_ key: RecipientKeyState, now: Date = Date()) {
        switch key {
        case .pgp(let fingerprint, let origin, let since, let isNew):
            detail = SigningNote.grouped(fingerprint)
            tone = isNew ? .changed : .plain
            self.origin = Self.dated(isNew ? "New key" : Self.words(for: origin), since, now: now)
        case .smime(let issuer, let validUntil, let since):
            let until: String = "until \(SigningNote.day(validUntil))"
            detail = issuer.isEmpty ? until : "\(issuer) · \(until)"
            tone = .plain
            origin = Self.dated(since == nil ? Self.words(for: .ownKey) : Self.words(for: .senderMail), since, now: now)
        case .missing(let problem):
            detail = nil
            tone = .missing
            switch problem {
            case .noKey: origin = "No key"
            case .expired: origin = "Expired"
            case .unusable: origin = "Can’t be used"
            case .notTrusted: origin = "Not trusted"
            }
        }
    }

    /// Where a key came from.
    ///
    /// - Parameter origin: The origin.
    /// - Returns: "From mail", "From a file" or "Your key".
    private static func words(for origin: PgpKeyOrigin) -> String {
        switch origin {
        case .senderMail: return "From mail"
        case .file: return "From a file"
        case .ownKey: return "Your key"
        }
    }

    /// Words with a date after them.
    ///
    /// - Parameters:
    ///   - words: The words.
    ///   - since: The date, Unix seconds; `nil` for none.
    ///   - now: The current time.
    /// - Returns: "From mail · 12 Nov", with the year when it is another one.
    private static func dated(_ words: String, _ since: Int64?, now: Date) -> String {
        guard let since else {
            return words
        }
        let date: Date = Date(timeIntervalSince1970: TimeInterval(since))
        let sameYear: Bool = Calendar.current.isDate(date, equalTo: now, toGranularity: .year)
        let day: Date.FormatStyle = .dateTime.day().month(.abbreviated)
        return "\(words) · \(date.formatted(sameYear ? day : day.year()))"
    }
}
