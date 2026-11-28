import ShideCore
import SwiftUI

/// One compose window: fields, the Markdown editor with an optional live
/// preview, and the Send bar. `Cmd+Return` sends; Esc or `Cmd+W` closes,
/// asking first when the draft has changes.
///
/// Seams: Zen mode (a full-screen variant of this view), attachments (a row
/// above the bottom bar), saved drafts (the close guard's discard path).
struct ComposeWindow: View {
    /// The draft.
    @Bindable var model: ComposeModel
    /// The registry, told when the window closes.
    let center: ComposeCenter
    /// The field focus.
    @FocusState private var focus: ComposeFieldFocus?
    /// Asks before closing a changed draft.
    @State private var closeGuard: ComposeCloseGuard = ComposeCloseGuard()
    /// Esc closes the window.
    @State private var keyMonitor: ComposeKeyMonitor = ComposeKeyMonitor()

    /// The window content.
    var body: some View {
        VStack(spacing: 0) {
            ComposeFields(model: model, focus: $focus)
            if let error = model.sendError {
                Label {
                    Text(error)
                } icon: {
                    IconView(.alert, color: Palette.danger)
                }
                .font(Typography.callout)
                .foregroundStyle(Palette.danger)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(Palette.inset)
            }
            HStack(spacing: 0) {
                MarkdownEditor(
                    text: model.draft.markdown,
                    focusAtStart: model.initialFocus == .body
                ) { model.setMarkdown($0) }
                if model.showsPreview {
                    Rectangle().fill(Palette.borderSubtle).frame(width: 1)
                    MessageWebView(document: model.previewDocument ?? "", messageID: nil) { _, _ in nil }
                        .frame(minWidth: 240)
                }
            }
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
            bottomBar
        }
        .background(Palette.surface)
        .frame(minWidth: 520, minHeight: 360)
        .navigationTitle(model.title)
        .background(WindowReader { window in
            closeGuard.attach(to: window, model: model)
            keyMonitor.window = window
        })
        .onAppear {
            keyMonitor.start()
            if model.initialFocus == .to {
                focus = .to
            }
        }
        .onDisappear {
            keyMonitor.stop()
            center.windowClosed(model.id)
        }
        .onChange(of: model.phase) { _, phase in
            switch phase {
            case .sent:
                closeGuard.closeAfterConfirmation()
            case .editing, .sending:
                return
            }
        }
        .confirmationDialog("Discard this message?", isPresented: $model.isConfirmingDiscard) {
            Button("Discard", role: .destructive) {
                model.approveDiscard()
                closeGuard.closeAfterConfirmation()
            }
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("Drafts are not saved yet.")
        }
    }

    /// The preview toggle, the shortcut hint and Send.
    private var bottomBar: some View {
        HStack(spacing: 10) {
            Toggle(isOn: Binding(get: { model.showsPreview }, set: { _ in model.togglePreview() })) {
                Label {
                    Text("Preview")
                } icon: {
                    IconView(.markdown)
                }
            }
            .toggleStyle(.button)
            .buttonStyle(.borderless)
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .help("Show the formatted message beside the Markdown (⇧⌘P)")
            Spacer()
            if model.phase == .sending {
                ProgressView().controlSize(.small)
            }
            Keycap(text: "⌘↩")
            Button {
                Task { await model.send() }
            } label: {
                Label {
                    Text("Send")
                } icon: {
                    IconView(.send, color: .white)
                }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(model.phase != .editing)
        }
        .font(Typography.body)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

/// The scene content for a compose window id: the draft's window, or nothing
/// (closing itself) when the draft is gone, for example a window restored at launch.
public struct ComposeRoot: View {
    /// The app's launcher, which owns the window model.
    let launcher: AppLauncher
    /// The compose window id.
    let id: UUID?
    /// Closes this window.
    @Environment(\.dismiss) private var dismiss: DismissAction

    /// Create the root.
    ///
    /// - Parameters:
    ///   - launcher: The app's launcher.
    ///   - id: The window id.
    public init(launcher: AppLauncher, id: UUID?) {
        self.launcher = launcher
        self.id = id
    }

    /// The compose window or an empty view that closes itself.
    public var body: some View {
        if let id, let app = launcher.model, let model = app.compose.model(for: id) {
            ComposeWindow(model: model, center: app.compose)
                .tint(Palette.accent)
        } else {
            Color.clear
                .frame(width: 1, height: 1)
                .onAppear { dismiss() }
        }
    }
}
