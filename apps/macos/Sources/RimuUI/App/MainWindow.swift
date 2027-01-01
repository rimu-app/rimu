import AppKit
import Quartz
import QuickLook
import SwiftUI

/// The main window, laid out as in the Figma "Main window" frame: the
/// sidebar (232 wide, collapsible), then the toolbar over the message list
/// (380 wide) and the reading pane. With mail tabs open, a tab bar sits
/// under the toolbar and a mail tab shows the same reading pane, over its own
/// reader and without the list. Columns resize by dragging their right
/// edges and stay as they were left (`MainColumns`). A window under 1100, or
/// more at a larger text size, has no sidebar column: the toolbar's button
/// opens the sidebar over the list (Figma "Reading view, small window"), and
/// a click beside it, Esc or choosing a mailbox closes it. The window's title
/// bar is hidden; the traffic lights sit in the sidebar's 52 pt title bar row.
public struct MainWindow: View {
    /// The window model.
    let model: AppModel
    /// Which pane has the keyboard.
    @FocusState private var focus: PaneFocus?
    /// Whether the system asks for less motion.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion: Bool
    /// Places the traffic lights on the sidebar's 52 pt title row.
    @State private var trafficLights: TrafficLights = TrafficLights.mainWindow()
    /// Watches whether the window's keys reach the list (the current row's focus ring).
    @State private var listKeyboard: ListKeyboardObserver = ListKeyboardObserver()
    /// The window showing this view, for handing keyboard focus back from text fields.
    @State private var hostWindow: NSWindow?
    /// The height of the window's content, which the search hint panel stays inside.
    @State private var windowHeight: CGFloat = .infinity
    /// Opens compose and message windows.
    @Environment(\.openWindow) private var openWindow: OpenWindowAction

    /// Create the window content.
    ///
    /// - Parameter model: The window model.
    public init(model: AppModel) {
        self.model = model
    }

    /// Sidebar, toolbar, list and reading pane, with the undo bar and key handling.
    public var body: some View {
        @Bindable var columns: MainColumns = model.columns
        return HStack(spacing: 0) {
            if columns.showsSidebarColumn {
                SidebarView(model: model, onCollapse: toggleSidebar)
                    .frame(width: columns.sidebarWidth)
                    .overlay(alignment: .trailing) {
                        ResizeHandle(
                            width: $columns.sidebarWidth, range: MainColumns.sidebarWidths, onEnded: columns.saveWidths)
                            .offset(x: 3)
                    }
                    .transition(Motion.transition(.move(edge: .leading), reduce: reduceMotion))
            }
            VStack(spacing: 0) {
                MainToolbar(model: model, focus: $focus, sidebarHidden: !columns.showsSidebarColumn, onShowSidebar: toggleSidebar)
                    // Above the list and pane, which the search hint panel overlaps.
                    .zIndex(1)
                if model.list.isSearch && model.tabs.active == nil {
                    SearchFilterBar(model: model)
                }
                if model.tabs.showsTabBar {
                    TabBar(model: model)
                }
                if let tab = model.tabs.active {
                    ReadingPaneView(model: model, reader: tab.reader, sidePadding: ReadingPaneView.mailTabSidePadding)
                        .id(tab.id)
                } else {
                    mailboxTab
                }
            }
        }
        // The window's width, also when the columns ask for more: measured as
        // the columns' own width, a window too small for them never counts as small.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .topLeading) { sidebarOverList }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width in
            columns.windowResized(to: width)
        }
        .environment(\.mainWindowHeight, windowHeight)
        .environment(\.contactLookup, model.contacts)
        .environment(\.showsIconTitles, model.appearance.showsIconTitles && columns.fitsIconTitles)
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { windowHeight = $0 }
        .ignoresSafeArea(.container, edges: .top)
        .quickLookPreview(quickLookBinding)
        .background(Palette.window)
        .background(WindowReader { window in
            hostWindow = window
            window?.isMovableByWindowBackground = true
            trafficLights.attach(to: window)
            listKeyboard.attach(to: window) { [model] in model.listKeyboardChanged($0) }
            if window == nil {
                model.listKeyboardChanged(false)
            }
        })
        .overlay(alignment: .bottom) {
            UndoBar(model: model)
        }
        .overlayPreferenceValue(SortChipAnchorKey.self) { anchor in
            GeometryReader { proxy in
                if model.sortMenu != nil, let anchor {
                    SortMenuView(model: model, chip: proxy[anchor])
                }
            }
        }
        .overlay {
            LabelDragCard(drag: model.labelDrag)
        }
        .overlay {
            if model.tabs.isMenuOpen && model.tabs.showsTabBar {
                TabsMenuView(model: model)
            }
        }
        .overlay {
            if let menu = model.rowMenu {
                RowMenuView(model: model, menu: menu)
            }
        }
        .overlay {
            if let picker = model.snoozePicker {
                SnoozePickerOverlay(model: model, picker: picker)
            }
        }
        .overlay {
            if let picker = model.movePicker {
                MovePickerView(model: model, picker: picker)
            }
            if model.palette.isOpen {
                CommandPaletteView(model: model)
            }
        }
        .overlay {
            switch model.question(in: model.mainWindow) {
            case .quit(let question):
                QuitQuestionDialog(model: model.quitQuestion, question: question)
            case .folderDelete(let request):
                FolderDeleteDialog(model: model, request: request)
            case .deletion(let request):
                DeletionDialog(model: model, request: request)
            case nil:
                EmptyView()
            }
        }
        .onAppear { model.mainWindowOpened() }
        .onDisappear {
            model.leaveQuestions(of: model.mainWindow)
            closeQuickLook()
        }
        .modifier(KeyCommands(
            perform: { command in model.start(command) },
            leaveSearch: { model.startOnSearchResults() },
            searchKey: { key in model.handleSearchKey(key) },
            tabKey: { key in model.handleTabKey(key) },
            threadKey: { key in
                // Only a key that does something is taken: with nothing selected in the
                // list, Left and Right stay with the view that has focus.
                guard model.usesThreadKey(key) else {
                    return false
                }
                model.startThreadKey(key)
                return true
            },
            resultInTab: { [model] in model.openSelectedResultInTab() },
            preset: { [model] in model.keymap.preset },
            // In a mail tab there is no list: Up and Down stay with the message (they scroll it).
            listArrows: { [model] in model.tabs.active == nil },
            isSuspended: { [model] in model.suspendsWindowShortcuts },
            editors: (model, { [model] in model.mainWindow }),
            quickReplyOwnsTyping: { [model] in model.quickReplyOwnsTyping },
            quickReplyKey: { [model] key in model.handleQuickReplyKey(key) },
            findOwnsTyping: { [model] in model.findOwnsTyping },
            findKey: { [model] key in model.handleFindKey(key) }
        ))
        .defaultFocus($focus, .list)
        .onChange(of: model.focusRequest) { _, request in
            applyFocusRequest(request)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.returnedToApp() }
        }
        .onChange(of: model.sidebarRevealRequest) { _, _ in
            // A search is being saved: its row is named in the sidebar.
            withAnimation(Motion.animation(.easeOut(duration: 0.18), reduce: reduceMotion)) {
                columns.revealSidebar()
            }
        }
        .onChange(of: model.compose.pendingOpen) { _, _ in
            openPendingComposeWindows()
        }
        .onAppear(perform: openPendingComposeWindows)
        .onChange(of: model.messageWindows.pendingOpen) { _, _ in
            openPendingMessageWindows()
        }
        .onAppear(perform: openPendingMessageWindows)
        .onChange(of: model.sources.pendingOpen) { _, _ in
            openPendingSourceWindows()
        }
        .onAppear(perform: openPendingSourceWindows)
        .onChange(of: model.activityWindowRequest) { _, _ in
            // Opens the Activity window, or brings it to the front.
            openWindow(id: ActivityWindow.sceneID)
        }
        .onChange(of: model.wantsOnboardingWindow) { _, wants in
            if wants {
                openWindow(id: OnboardingWindow.sceneID)
                model.onboardingWindowOpened()
            }
        }
        .onChange(of: model.sidebar.hasLoaded) { _, loaded in
            // With no account yet, onboarding replaces the empty state.
            if loaded && model.sidebar.sections.isEmpty && model.sidebar.loadError == nil {
                model.beginOnboarding()
            }
        }
    }

    /// Tab 1, the mailbox: the message list and the reading pane.
    private var mailboxTab: some View {
        let columns: MainColumns = model.columns
        return HStack(spacing: 0) {
            MessageListView(model: model, focus: $focus)
                .frame(width: columns.shownListWidth)
                .overlay(alignment: .trailing) {
                    // Drags start at the width that is drawn, which can be less than the kept one.
                    ResizeHandle(
                        width: Binding(get: { columns.shownListWidth }, set: { columns.listWidth = $0 }),
                        range: columns.listLimits, onEnded: columns.saveWidths)
                        .offset(x: 3)
                }
            if model.list.source == .outbox {
                OutboxReadingPane(model: model)
            } else if model.showsBulkView {
                BulkSelectionPane(model: model)
            } else {
                ReadingPaneView(model: model, reader: model.reader)
            }
        }
    }

    /// The attachment Quick Look shows; closing the panel clears it. The
    /// panel also writes back the file it was given, which changes nothing.
    private var quickLookBinding: Binding<URL?> {
        Binding(
            get: { model.quickLookURL },
            set: { file in
                if file == nil {
                    model.closeQuickLook()
                }
            })
    }

    /// Close Quick Look with the window, which it would otherwise outlive.
    private func closeQuickLook() {
        model.closeQuickLook()
        if QLPreviewPanel.sharedPreviewPanelExists() {
            QLPreviewPanel.shared().close()
        }
    }

    /// The sidebar over the list and pane of a small window, with the shadow
    /// every floating panel has; a click beside it closes it.
    @ViewBuilder private var sidebarOverList: some View {
        if model.columns.showsSidebarOverList {
            ZStack(alignment: .topLeading) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(perform: toggleSidebar)
                    .accessibilityHidden(true)
                SidebarView(model: model, onCollapse: toggleSidebar)
                    .frame(width: model.columns.sidebarWidth)
                    // Only the panel casts it, not each row in it.
                    .background(Palette.sidebar.popoverShadow())
                    .transition(Motion.transition(.move(edge: .leading), reduce: reduceMotion))
            }
        }
    }

    /// Show or hide the sidebar.
    private func toggleSidebar() {
        withAnimation(Motion.animation(.easeOut(duration: 0.18), reduce: reduceMotion)) {
            model.columns.toggleSidebar()
        }
    }

    /// Open the compose windows the model asked for.
    private func openPendingComposeWindows() {
        for id in model.compose.takePendingOpen() {
            openWindow(value: id)
        }
    }

    /// Open the message windows the model asked for; one that is already
    /// open comes to the front.
    private func openPendingMessageWindows() {
        for id in model.messageWindows.takePendingOpen() {
            openWindow(id: MessageWindowRoot.sceneID, value: id)
        }
    }

    /// Open the message source windows the model asked for; one that is
    /// already open comes to the front.
    private func openPendingSourceWindows() {
        for id in model.sources.takePendingOpen() {
            openWindow(id: MessageSourceRoot.sceneID, value: id)
        }
    }

    /// Move focus as the model asked, then acknowledge.
    ///
    /// - Parameter request: The pending request, if any.
    private func applyFocusRequest(_ request: FocusRequest?) {
        guard let request else {
            return
        }
        switch request {
        case .search:
            // The search field focuses itself through AppKit (see
            // `TextFieldFocuser`), driven by `model.searchFocusToken`.
            // Assigning `@FocusState` here as well made SwiftUI move the
            // keyboard to its hosting view right after, undoing that.
            break
        case .list:
            focus = .list
            // The list takes no keyboard focus of its own, so make the text
            // field give it up; otherwise shortcuts would be typed into it.
            if let window: NSWindow = hostWindow, window.firstResponder is NSTextView {
                window.makeFirstResponder(nil)
            }
        }
        model.focusRequestHandled()
    }
}
