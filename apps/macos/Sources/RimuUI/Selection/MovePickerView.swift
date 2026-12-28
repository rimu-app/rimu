import AppKit
import SwiftUI

/// The Move picker (Figma "Several selected, move" 154:16495) and the Label
/// picker (Figma "Label picker" 332:40586: icon/tag, the account's labels
/// only, a check on those every conversation has, "Enter" add or remove), in the
/// command palette's place and style: a 560 pt card (radius 12, bg/elevated,
/// border/subtle, Popover shadow) over a bg/overlay scrim. An input row
/// (icon/folder, "Move N conversations to…" in 17 pt, the esc keycap), the
/// account's header (icon and name, Section style) over Palette rows for its
/// destinations, and a footer ("↑↓" move, "Enter" move here). Typing
/// filters; Up/Down move, Enter or a click moves, Esc or a click outside closes.
/// Text that matches nothing offers one row, icon/plus and Create “name”
/// ("Enter" create; Figma "Label picker, new label" 332:40815). Moving a
/// folder of the sidebar (Figma "Folder levels") has "Top level of Work"
/// with the account's icon first, and creates nothing.
struct MovePickerView: View {
    /// The main window model.
    let model: AppModel
    /// The picker.
    @Bindable var picker: MovePickerModel
    /// Whether the query field has focus.
    @FocusState private var queryFocused: Bool
    /// Bumped on appear to focus the query field through AppKit: with a
    /// message open its web view holds the keyboard, and `@FocusState` alone
    /// cannot take it away (see `TextFieldFocuser`).
    @State private var focusToken: Int = 0
    /// Arrows, Return and Esc while the picker is open.
    @State private var keys: PaletteKeyMonitor = PaletteKeyMonitor()

    /// Scrim and card.
    var body: some View {
        ZStack(alignment: .top) {
            Palette.overlay
                .ignoresSafeArea()
                .onTapGesture { model.closeMovePicker() }
            card
                .padding(.top, 120)
        }
        .background(WindowReader { keys.window = $0 })
        .onAppear {
            queryFocused = true
            focusToken += 1
            keys.start { key in handle(key) }
        }
        .onDisappear { keys.stop() }
        // Focus stays in the query field, so the highlighted row is said aloud.
        .onChange(of: spokenChoice) { _, spoken in
            if let spoken {
                Announcer.say(spoken)
            }
        }
    }

    /// What is said for the row Enter would pick: the highlighted
    /// destination, else the create row.
    private var spokenChoice: String? {
        switch picker.choice {
        case .destination(let destination):
            return destination.title
        case .create(let name):
            return "Create “\(name)”"
        case nil:
            return nil
        }
    }

    /// The card.
    private var card: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                IconView(inputIcon, size: Metrics.scaled(16))
                TextField("", text: $picker.query, prompt: Text(picker.prompt).foregroundStyle(Palette.textTertiary))
                    .textFieldStyle(.plain)
                    .font(.system(size: Typography.size(17)))
                    .tracking(Typography.titleTracking)
                    .foregroundStyle(Palette.textPrimary)
                    .focused($queryFocused)
                    .background(TextFieldFocuser(token: focusToken))
                    .accessibilityLabel(inputLabel)
                Keycap(text: "esc")
            }
            .padding(.top, 14)
            .padding(.bottom, 14)
            .padding(.leading, 16)
            .padding(.trailing, 12)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Palette.borderSubtle).frame(height: 1)
            }
            destinations
            footer
        }
        .frame(width: Metrics.scaled(560))
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .popoverShadow()
        .menuAccessibility(label: inputLabel)
    }

    /// The input row's icon: a folder for Move, a tag for Label and for moving a label.
    private var inputIcon: Icon {
        switch picker.purpose {
        case .move:
            return .folder
        case .label:
            return .tag
        case .folder(let folder):
            return folder.isLabel ? .tag : .folder
        }
    }

    /// The query field's accessibility label.
    private var inputLabel: String {
        switch picker.purpose {
        case .move:
            return "Move to"
        case .label:
            return "Label"
        case .folder(let folder):
            return "Move \(folder.name) into"
        }
    }

    /// The account header and the destinations (padding 6/8/8/8).
    private var destinations: some View {
        let list: [MoveDestination] = picker.results
        return ScrollViewReader { proxy in
            AtMostHeight(limit: Metrics.scaled(320)) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 6) {
                            AccountIconView(index: picker.accountIndex)
                            Text(picker.accountName.uppercased())
                                .font(Typography.section)
                                .tracking(Typography.sectionTracking)
                                .foregroundStyle(Palette.textTertiary)
                                .frame(height: Metrics.scaled(14))
                        }
                        .padding(.top, 8)
                        .padding(.bottom, 4)
                        .padding(.leading, 12)
                        ForEach(Array(list.enumerated()), id: \.element.id) { index, destination in
                            Button {
                                model.startChoice(.destination(destination))
                            } label: {
                                PaletteRowView(
                                    icon: destination.icon, title: destination.title,
                                    state: index == picker.highlighted ? .selected : .normal,
                                    checked: picker.isChecked(destination),
                                    accountIndex: destination.mailboxID == nil ? picker.accountIndex : nil)
                            }
                            .buttonStyle(.plain)
                            .onHover { inside in
                                if inside { picker.highlight(index) }
                            }
                            .accessibilityLabel(destination.title)
                            .accessibilityValue(picker.isChecked(destination) ? "checked" : "")
                            .accessibilityAddTraits(index == picker.highlighted ? [.isSelected] : [])
                            .id(destination.id)
                        }
                        if let name = picker.createName {
                            Button {
                                model.startChoice(.create(name: name))
                            } label: {
                                PaletteRowView(icon: .plus, title: "Create “\(name)”", state: .selected)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Create “\(name)”")
                            .accessibilityAddTraits(.isSelected)
                        }
                    }
                    .padding(.top, 6)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                }
            }
            .keepsChosenRowInView(reveals: picker.reveals) {
                if let destination = picker.selected {
                    proxy.scrollTo(destination.id)
                }
            }
        }
    }

    /// Key hints on bg/window with a top hairline (padding 8/16, 14 apart).
    private var footer: some View {
        HStack(spacing: 14) {
            hint("↑↓", picker.arrowsHint)
            hint("Enter", picker.enterHint)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .padding(.leading, 16)
        .background(Palette.window)
        .overlay(alignment: .top) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
        // Key hints: the keys work without them, and VoiceOver hears the highlighted row.
        .accessibilityHidden(true)
    }

    /// A keycap and what it does.
    ///
    /// - Parameters:
    ///   - key: The keys.
    ///   - action: What they do.
    /// - Returns: The hint.
    private func hint(_ key: String, _ action: String) -> some View {
        HStack(spacing: 5) {
            Keycap(text: key)
            Text(action)
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .foregroundStyle(Palette.textTertiary)
        }
    }

    /// Carry out a picker key.
    ///
    /// - Parameter key: The key.
    /// - Returns: Whether it was used.
    private func handle(_ key: PaletteKey) -> Bool {
        switch key {
        case .up:
            picker.move(by: -1)
        case .down:
            picker.move(by: 1)
        case .run:
            if let choice = picker.choice {
                model.startChoice(choice)
            }
        case .close:
            model.closeMovePicker()
        }
        return true
    }
}
