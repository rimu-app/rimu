import AppKit
import SwiftUI

/// A conversation in a window of its own, after the Figma "Message window":
/// a 52 pt title bar (bg/window, the subject centred, a 1 pt border/subtle
/// line below) over the reading pane a mail tab shows, with 48 at the sides.
/// The window's own title bar is hidden; the traffic lights sit on the title
/// row as in a compose window. While the window has the keyboard, the mail
/// shortcuts and commands act on its conversation.
struct MessageWindow: View {
    /// The main window model.
    let model: AppModel
    /// The conversation shown.
    let tab: MailTab
    /// Places the traffic lights on the 52 pt title row.
    @State private var trafficLights: TrafficLights = TrafficLights.composeWindow()
    /// Tells the model when this window gets or loses the keyboard.
    @State private var keyObserver: WindowKeyObserver = WindowKeyObserver()

    /// The window's width, which decides whether titles fit under the icons.
    @State private var width: CGFloat = .infinity

    /// The title bar over the conversation, with the undo bar and key handling.
    var body: some View {
        VStack(spacing: 0) {
            MessageWindowTitleBar(title: tab.title)
            ReadingPaneView(model: model, reader: tab.reader, sidePadding: ReadingPaneView.messageWindowSidePadding)
        }
        .environment(\.contactLookup, model.contacts)
        .environment(\.showsIconTitles, model.appearance.showsIconTitles && IconTitles.fit(paneWidth: width))
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        .background(Palette.surface)
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 560, minHeight: 420)
        .modifier(QuickLookPresenter(model: model, host: .message(tab.id)))
        .navigationTitle(tab.title)
        .overlay(alignment: .bottom) {
            UndoBar(model: model)
        }
        .overlay {
            switch model.question(in: .message(tab.id)) {
            case .deletion(let request):
                DeletionDialog(model: model, request: request)
            case .quit, .folderDelete, nil:
                // The first two are the main window's.
                EmptyView()
            }
        }
        .background(WindowReader { window in
            window?.isMovableByWindowBackground = true
            trafficLights.attach(to: window)
            let center: MessageWindowCenter = model.messageWindows
            let id: UUID = tab.id
            keyObserver.attach(to: window) { isKey in
                if isKey {
                    center.focus(id)
                } else {
                    center.blur(id)
                }
            }
        })
        .modifier(KeyCommands(
            perform: { [model] command in model.start(command) },
            leaveSearch: {},
            // Cmd+W closes the window and Cmd+1…9 do nothing here: both are left to AppKit.
            tabKey: { _ in false },
            threadKey: { _ in false },
            preset: { [model] in model.keymap.preset },
            isSuspended: { [model, tab] in model.suspendsShortcuts(in: .message(tab.id)) },
            editors: (model, { [tab] in .message(tab.id) }),
            quickReplyOwnsTyping: { [model] in model.quickReplyOwnsTyping },
            quickReplyKey: { [model] key in model.handleQuickReplyKey(key) },
            findOwnsTyping: { [model] in model.findOwnsTyping },
            findKey: { [model] key in model.handleFindKey(key) }
        ))
        .onDisappear {
            trafficLights.detach()
            keyObserver.detach()
            model.leaveQuestions(of: .message(tab.id))
            model.messageWindows.windowClosed(tab.id)
        }
    }
}

/// The message window's title row: 52 high on bg/window, the subject centred
/// (Headline, text/primary, one line, clear of the traffic lights), with a
/// 1 pt border/subtle line below.
struct MessageWindowTitleBar: View {
    /// The conversation's subject.
    let title: String

    /// The lights' space and the centred title.
    var body: some View {
        Text(title)
            .font(Typography.headline)
            .foregroundStyle(Palette.textPrimary)
            .lineLimit(1)
            .padding(.horizontal, 120)
            .frame(maxWidth: .infinity)
            .frame(height: Metrics.scaled(52))
            .background(Palette.window)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Palette.borderSubtle).frame(height: 1)
            }
    }
}

/// The scene content for a message window id: the conversation's window, or
/// nothing (closing itself) when the conversation is gone: archived or
/// trashed from the window, or a window restored at launch.
public struct MessageWindowRoot: View {
    /// The scene id of the message windows.
    public static let sceneID: String = "message"

    /// The app's launcher, which owns the window model.
    let launcher: AppLauncher
    /// The message window id.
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

    /// The message window or an empty view that closes itself.
    public var body: some View {
        if let id, let app = launcher.model, let tab = app.messageWindows.window(for: id) {
            MessageWindow(model: app, tab: tab)
                .tint(Palette.accent)
        } else {
            Color.clear
                .frame(width: 1, height: 1)
                .onAppear { dismiss() }
        }
    }
}
