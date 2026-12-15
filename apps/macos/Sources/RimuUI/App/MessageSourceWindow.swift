import AppKit
import SwiftUI

/// The message source window (Figma "37 · Save message and show original":
/// "Message source window, headers" 547:68328 and "…, raw message"
/// 545:67694): the 52 pt title bar of a message window with the subject,
/// a bar with the "Headers | Raw Message" switch, a caption, Copy and
/// Save…, and under it the showing view as selectable text on bg/surface.
/// `⌘F` searches the showing view.
struct MessageSourceWindow: View {
    /// The main window model.
    let model: AppModel
    /// The window's message.
    let source: MessageSourceModel
    /// Places the traffic lights on the 52 pt title row.
    @State private var trafficLights: TrafficLights = TrafficLights.composeWindow()
    /// Tells the model when this window gets or loses the keyboard.
    @State private var keyObserver: WindowKeyObserver = WindowKeyObserver()

    /// Title bar, bar, the line above a cut raw message, and the text.
    var body: some View {
        VStack(spacing: 0) {
            MessageWindowTitleBar(title: source.title)
            MessageSourceBar(
                source: source,
                onCopy: copy,
                onSave: { [model, source] in
                    Task { await model.saveMessage(id: source.messageID, subject: source.subject) }
                })
            if let notice = source.cutNotice {
                Text(notice)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .background(Palette.surface)
            }
            content
        }
        .background(Palette.surface)
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 560, minHeight: 320)
        .navigationTitle(source.title)
        .background(WindowReader { window in
            window?.isMovableByWindowBackground = true
            trafficLights.attach(to: window)
            let center: MessageSourceCenter = model.sources
            let id: UUID = source.id
            keyObserver.attach(to: window) { isKey in
                if isKey {
                    center.focus(id)
                } else {
                    center.blur(id)
                }
            }
        })
        .onDisappear {
            trafficLights.detach()
            keyObserver.detach()
            model.sources.windowClosed(source.id)
        }
    }

    /// The showing view: nothing while the message is read, the reason
    /// when it could not be, else its text.
    @ViewBuilder private var content: some View {
        switch source.content {
        case .loading:
            Palette.surface.frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let reason):
            Text(reason)
                .font(Typography.body)
                .foregroundStyle(Palette.textSecondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
        case .loaded(let headers, let raw):
            SourceTextView(
                document: SourceDocument(view: source.view, headers: headers, raw: raw),
                // Colours and sizes are read when the text is built: build it again when either changes.
                look: SourceLook(
                    theme: ActiveTheme.shared.theme, scale: Metrics.factor,
                    increasedContrast: DisplayContrast.shared.isIncreased))
        }
    }

    /// Copy the showing view to the pasteboard.
    private func copy() {
        guard let text = source.copyText else {
            return
        }
        let pasteboard: NSPasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

/// The bar under the title (Figma "Original bar" 547:68335): 53 high on
/// bg/window with a 1 pt border/subtle line below, padding 10/16/10/20 and
/// 12 between the switch, the caption (Caption, text/secondary, taking the
/// free width) and the two Secondary buttons.
struct MessageSourceBar: View {
    /// The window's message.
    let source: MessageSourceModel
    /// Copies the showing view.
    let onCopy: () -> Void
    /// Saves the message.
    let onSave: () -> Void

    /// The switch, the caption and the buttons.
    var body: some View {
        HStack(spacing: 12) {
            MessageSourceSwitch(selection: source.view) { source.view = $0 }
            Text(source.caption)
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            RimuButton(title: "Copy", kind: .secondary, action: onCopy)
                .disabled(source.copyText == nil)
                .accessibilityLabel(copyLabel)
            RimuButton(title: "Save…", kind: .secondary, action: onSave)
                .accessibilityLabel("Save Message")
        }
        .padding(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 16))
        .background(Palette.window)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
    }

    /// What VoiceOver says for Copy: which view it copies.
    private var copyLabel: String {
        switch source.view {
        case .headers: return "Copy Headers"
        case .raw: return "Copy Raw Message"
        }
    }
}

/// The "Headers | Raw Message" switch (Figma 547:68348): a bg/inset track of
/// radius 7 with 2 around and between two segments of radius 5 and padding
/// 4/12, Body Medium; the selected one is bg/surface with a 1 pt
/// border/subtle outline and a text/primary label, the other has no fill
/// and a text/secondary label.
struct MessageSourceSwitch: View {
    /// The view showing.
    let selection: MessageSourceView
    /// Shows another view.
    let onSelect: (MessageSourceView) -> Void

    /// The two segments on their track.
    var body: some View {
        HStack(spacing: 2) {
            ForEach(MessageSourceView.allCases, id: \.self) { view in
                segment(view)
            }
        }
        .padding(2)
        .background(Palette.inset, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("View")
    }

    /// One segment.
    ///
    /// - Parameter view: The view it shows.
    /// - Returns: The segment's button.
    private func segment(_ view: MessageSourceView) -> some View {
        let isSelected: Bool = view == selection
        return Button {
            onSelect(view)
        } label: {
            Text(view.title)
                .font(Typography.bodyMedium)
                .foregroundStyle(isSelected ? Palette.textPrimary : Palette.textSecondary)
                .frame(height: Metrics.scaled(18))
                .padding(.vertical, 5)
                // The selected segment's outline is inside its 13; the plain one has 12 (Figma 79 and 110 wide).
                .padding(.horizontal, isSelected ? 13 : 12)
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Palette.surface)
                        RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(UndimmedButtonStyle())
        .accessibilityLabel(view.title)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

/// The scene content for a message source window id: the window, or
/// nothing (closing itself) when its message is gone (a window restored at launch).
public struct MessageSourceRoot: View {
    /// The scene id of the message source windows.
    public static let sceneID: String = "message-source"

    /// The app's launcher, which owns the window model.
    let launcher: AppLauncher
    /// The source window id.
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

    /// The source window or an empty view that closes itself.
    public var body: some View {
        if let id, let app = launcher.model, let source = app.sources.window(for: id) {
            MessageSourceWindow(model: app, source: source)
                .tint(Palette.accent)
        } else {
            Color.clear
                .frame(width: 1, height: 1)
                .onAppear { dismiss() }
        }
    }
}
