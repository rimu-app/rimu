import AppKit
import SwiftUI

/// The Move picker (Figma "Several selected, move" 154:16495), in the
/// command palette's place and style: a 560 pt card (radius 12, bg/elevated,
/// border/subtle, Popover shadow) over a bg/overlay scrim. An input row
/// (icon/folder, "Move N conversations to…" in 17 pt, the esc keycap), the
/// account's header (icon and name, Section style) over Palette rows for its
/// destinations, and a footer ("↑↓" move, "Enter" move here). Typing
/// filters; Up/Down move, Enter or a click moves, Esc or a click outside closes.
struct MovePickerView: View {
    /// The main window model.
    let model: AppModel
    /// The picker.
    @Bindable var picker: MovePickerModel
    /// Whether the query field has focus.
    @FocusState private var queryFocused: Bool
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
            keys.start { key in handle(key) }
        }
        .onDisappear { keys.stop() }
    }

    /// The card.
    private var card: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                IconView(.folder)
                TextField("", text: $picker.query, prompt: Text(picker.prompt).foregroundStyle(Palette.textTertiary))
                    .textFieldStyle(.plain)
                    .font(.system(size: 17))
                    .tracking(Typography.titleTracking)
                    .foregroundStyle(Palette.textPrimary)
                    .focused($queryFocused)
                    .accessibilityLabel("Move to")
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
        .frame(width: 560)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .popoverShadow()
    }

    /// The account header and the destinations (padding 6/8/8/8).
    private var destinations: some View {
        let list: [MoveDestination] = picker.results
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        AccountIconView(index: picker.accountIndex)
                        Text(picker.accountName.uppercased())
                            .font(Typography.section)
                            .tracking(Typography.sectionTracking)
                            .foregroundStyle(Palette.textTertiary)
                            .frame(height: 14)
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 4)
                    .padding(.leading, 12)
                    ForEach(Array(list.enumerated()), id: \.element.id) { index, destination in
                        Button {
                            Task { await model.move(to: destination) }
                        } label: {
                            PaletteRowView(
                                icon: destination.icon, title: destination.title,
                                state: index == picker.highlighted ? .selected : .normal)
                        }
                        .buttonStyle(.plain)
                        .onHover { inside in
                            if inside { picker.highlight(index) }
                        }
                        .id(destination.id)
                    }
                }
                .padding(.top, 6)
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .frame(maxHeight: 320)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: picker.highlighted) { _, index in
                if list.indices.contains(index) {
                    proxy.scrollTo(list[index].id)
                }
            }
        }
    }

    /// Key hints on bg/window with a top hairline (padding 8/16, 14 apart).
    private var footer: some View {
        HStack(spacing: 14) {
            hint("↑↓", "move")
            hint("Enter", "move here")
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .padding(.leading, 16)
        .background(Palette.window)
        .overlay(alignment: .top) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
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
            if let destination = picker.selected {
                Task { await model.move(to: destination) }
            }
        case .close:
            model.closeMovePicker()
        }
        return true
    }
}
