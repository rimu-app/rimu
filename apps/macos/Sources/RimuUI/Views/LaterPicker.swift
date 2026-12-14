import SwiftUI

/// What a time is being picked for; it decides the presets, the note under
/// them and the popover's button.
public enum LaterPurpose: Equatable, Sendable {
    /// Snoozing conversations.
    case snooze
    /// Scheduling a message.
    case sendLater

    /// The presets to offer at a time.
    ///
    /// - Parameter now: The current time.
    /// - Returns: The menu's preset rows.
    func choices(now: Date) -> [LaterChoice] {
        switch self {
        case .snooze: return LaterTimes.snoozeChoices(now: now)
        case .sendLater: return LaterTimes.sendLaterChoices(now: now)
        }
    }

    /// The menu's last, disabled line, if it has one.
    var note: String? {
        switch self {
        case .snooze: return nil
        case .sendLater: return "Sends only while Rimu is open"
        }
    }

    /// The button of "Pick Date and Time…".
    var pickButton: String {
        switch self {
        case .snooze: return "Snooze"
        case .sendLater: return "Schedule"
        }
    }

    /// The menu's accessibility label.
    var menuLabel: String {
        switch self {
        case .snooze: return "Snooze"
        case .sendLater: return "Send Later"
        }
    }
}

/// The Snooze and Send Later menus and their "Pick Date and Time…" popover
/// (Figma "32 · Snooze and send later"): the menu first, the popover in
/// its place once that row is chosen. The host places it; Esc or a click
/// outside it (and outside its anchor) closes it.
struct LaterPicker: View {
    /// Which step shows.
    enum Stage: Equatable {
        /// The menu of presets.
        case menu
        /// The date and time popover.
        case pick
    }

    /// What the time is for.
    let purpose: LaterPurpose
    /// The frame (global) of the control that opened it, where a click is not "outside".
    let anchor: CGRect
    /// The current time (the presets are worked out once, when it opens).
    let now: Date
    /// The step it opens at (snapshots open the popover directly).
    var opensAt: Stage = .menu
    /// A time was chosen.
    let onChoose: @MainActor (Date) -> Void
    /// Closes it.
    let onClose: @MainActor () -> Void

    /// The step showing.
    @State private var stage: Stage?

    /// The menu or the popover.
    var body: some View {
        switch stage ?? opensAt {
        case .menu:
            LaterMenuCard(
                purpose: purpose, anchor: anchor, now: now, onChoose: onChoose, onPick: { stage = .pick }, onClose: onClose)
        case .pick:
            DateTimePopover(purpose: purpose, anchor: anchor, now: now, onChoose: onChoose, onClose: onClose)
        }
    }

    /// The size of a step's card, for placing it.
    ///
    /// - Parameters:
    ///   - stage: The step.
    ///   - purpose: What the time is for.
    ///   - now: The current time.
    ///   - scale: The text size's factor (1 at Default): the rows, the
    ///     width and the date popover grow with the text.
    /// - Returns: The card's size.
    static func size(of stage: Stage, purpose: LaterPurpose, now: Date, scale: CGFloat = 1) -> CGSize {
        switch stage {
        case .menu:
            let rows: Int = purpose.choices(now: now).count + 1 + (purpose.note == nil ? 0 : 1)
            let separators: Int = purpose.note == nil ? 1 : 2
            return CGSize(
                width: RowMenu.width(scale: scale),
                height: CGFloat(rows) * RowMenu.rowHeight(scale: scale) + CGFloat(separators) * 9 + 2 * RowMenu.padding)
        case .pick:
            return CGSize(width: TextScale.scaled(300, by: scale), height: TextScale.scaled(122, by: scale))
        }
    }
}

/// The menu of preset times (Figma 496:59271, 496:59828), in the row
/// menu's style: 228 wide, radius 8, padding 4; rows 28 high with the
/// title (Body, text/primary) and the time at the right (Body,
/// text/tertiary); a line, "Pick Date and Time…", and for Send Later a
/// line and the note (Body, text/tertiary, not a choice). Up/Down move,
/// Return or a click chooses.
struct LaterMenuCard: View {
    /// What the time is for.
    let purpose: LaterPurpose
    /// The frame (global) of the control that opened it.
    let anchor: CGRect
    /// The current time.
    let now: Date
    /// A preset was chosen.
    let onChoose: @MainActor (Date) -> Void
    /// "Pick Date and Time…" was chosen.
    let onPick: @MainActor () -> Void
    /// Closes the menu.
    let onClose: @MainActor () -> Void

    /// The highlighted row: a preset's index, or the presets' count for "Pick Date and Time…".
    @State private var highlighted: Int?
    /// Arrows, Return and Esc while the menu is open.
    @State private var keys: PaletteKeyMonitor = PaletteKeyMonitor()
    /// Closes the menu on a click away.
    @State private var clicks: OutsideClickMonitor = OutsideClickMonitor()

    /// The preset rows.
    private var choices: [LaterChoice] {
        purpose.choices(now: now)
    }

    /// The menu card.
    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(choices.enumerated()), id: \.offset) { index, choice in
                row(title: choice.title, time: LaterTimes.label(choice.date, now: now), index: index) {
                    onChoose(choice.date)
                }
            }
            separator
            row(title: "Pick Date and Time…", time: nil, index: choices.count, action: onPick)
            if let note = purpose.note {
                separator
                Text(note)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: Metrics.scaled(18), alignment: .leading)
                    .padding(.horizontal, 8)
                    .frame(height: RowMenu.rowHeight(scale: Metrics.factor))
            }
        }
        .padding(RowMenu.padding)
        .frame(width: RowMenu.width(scale: Metrics.factor))
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        // One layer, so the shadow falls around the card only.
        .compositingGroup()
        .popoverShadow()
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame in
            clicks.insideFrames = [frame, anchor]
        }
        .background(WindowReader { window in
            keys.window = window
            clicks.window = window
        })
        .onAppear {
            keys.start { key in handle(key) }
            clicks.start { onClose() }
        }
        .onDisappear {
            keys.stop()
            clicks.stop()
        }
        .menuAccessibility(label: purpose.menuLabel)
    }

    /// The line between groups.
    private var separator: some View {
        Rectangle()
            .fill(Palette.borderSubtle)
            .frame(height: 1)
            .padding(.vertical, 4)
            .padding(.horizontal, 8)
            .accessibilityHidden(true)
    }

    /// One row.
    ///
    /// - Parameters:
    ///   - title: The title.
    ///   - time: The time at the right, if any.
    ///   - index: Its place among the rows that can be chosen.
    ///   - action: What choosing it does.
    /// - Returns: The row.
    private func row(title: String, time: String?, index: Int, action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: Metrics.scaled(18), alignment: .leading)
                if let time {
                    Text(time)
                        .font(Typography.body)
                        .monospacedDigit()
                        .foregroundStyle(Palette.textTertiary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: RowMenu.rowHeight(scale: Metrics.factor))
            .background(
                highlighted == index ? Palette.hover : Color.clear,
                in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                highlighted = index
            }
        }
        .menuItemAccessibility(
            title: MenuAccessibility.spokenTitle(title, trailing: time), selected: highlighted == index,
            focusOnOpen: index == (highlighted ?? 0))
    }

    /// Handle a menu key.
    ///
    /// - Parameter key: The key.
    /// - Returns: `true`: the menu takes every one of these keys.
    private func handle(_ key: PaletteKey) -> Bool {
        let last: Int = choices.count
        switch key {
        case .up:
            highlighted = highlighted.map { max(0, $0 - 1) } ?? last
        case .down:
            highlighted = highlighted.map { min(last, $0 + 1) } ?? 0
        case .run:
            if let highlighted {
                if highlighted < choices.count {
                    onChoose(choices[highlighted].date)
                } else {
                    onPick()
                }
            }
        case .close:
            onClose()
        }
        return true
    }
}

/// "Pick Date and Time…" (Figma 496:60134, 496:60148): the note popover
/// card with the heading "PICK DATE AND TIME", a date field and a time
/// field side by side (the system's fields, each in a 30 pt box, radius 6,
/// bg/surface, border/control; padding 4/10/8/10, 8 apart) and one button,
/// "Snooze" or "Schedule" (padding 4/10/8/10). It starts at tomorrow
/// 08:00; a time that is not in the future disables the button.
struct DateTimePopover: View {
    /// What the time is for.
    let purpose: LaterPurpose
    /// The frame (global) of the control that opened it.
    let anchor: CGRect
    /// The current time when it opened.
    let now: Date
    /// The button was pressed with a time in the future.
    let onChoose: @MainActor (Date) -> Void
    /// Closes the popover.
    let onClose: @MainActor () -> Void

    /// The time in the fields; `nil` until changed (tomorrow 08:00).
    @State private var picked: Date?

    /// The fields' time.
    private var date: Binding<Date> {
        Binding(get: { picked ?? LaterTimes.defaultPick(now: now) }, set: { picked = $0 })
    }

    /// The popover card.
    var body: some View {
        NotePopoverCard(anchor: anchor, label: "Pick Date and Time", onClose: onClose) {
            NotePopoverHeading(title: "PICK DATE AND TIME")
            HStack(spacing: 8) {
                field(.date)
                field(.time)
            }
            .padding(.top, 4)
            .padding(.trailing, 10)
            .padding(.bottom, 8)
            .padding(.leading, 10)
            SettingsButton(title: purpose.pickButton) {
                onChoose(date.wrappedValue)
            }
            .disabled(!DateTimePopover.canChoose(date.wrappedValue))
            .opacity(DateTimePopover.canChoose(date.wrappedValue) ? 1 : 0.45)
            .padding(.top, 4)
            .padding(.trailing, 10)
            .padding(.bottom, 8)
            .padding(.leading, 10)
        }
    }

    /// Whether a time can be chosen: only one in the future.
    ///
    /// - Parameters:
    ///   - date: The time in the fields.
    ///   - now: The current time.
    /// - Returns: Whether the button is enabled.
    static func canChoose(_ date: Date, now: Date = Date()) -> Bool {
        date > now
    }

    /// One of the two fields in its box.
    ///
    /// - Parameter parts: The date, or the hour and minute.
    /// - Returns: The field.
    private func field(_ parts: SystemDateField.Parts) -> some View {
        SystemDateField(parts: parts, date: date)
            .padding(.leading, 6)
            .padding(.trailing, 6)
            .frame(height: Metrics.scaled(30))
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.borderControl, lineWidth: 1))
    }
}
