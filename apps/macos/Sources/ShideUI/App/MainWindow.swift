import SwiftUI

/// The three-pane main window: sidebar, message list and reading pane, with
/// the search field on top and the Gmail keyboard shortcuts.
public struct MainWindow: View {
    /// The window model.
    let model: AppModel
    /// Which pane has the keyboard.
    @FocusState private var focus: PaneFocus?
    /// Which columns are visible; the sidebar can be collapsed.
    @State private var columns: NavigationSplitViewVisibility = .all

    /// Create the window content.
    ///
    /// - Parameter model: The window model.
    public init(model: AppModel) {
        self.model = model
    }

    /// The split view with toolbar, undo bar and key handling.
    public var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
        } content: {
            MessageListView(model: model, focus: $focus)
                .navigationSplitViewColumnWidth(min: 280, ideal: 360, max: 560)
        } detail: {
            ReadingPaneView(model: model)
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                SearchField(model: model, focus: $focus)
            }
        }
        .overlay(alignment: .bottom) {
            UndoBar(model: model)
        }
        .modifier(KeyCommands { command in Task { await model.perform(command) } })
        .defaultFocus($focus, .list)
        .onChange(of: model.focusRequest) { _, request in
            applyFocusRequest(request)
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
            focus = .search
        case .list:
            focus = .list
        }
        model.focusRequestHandled()
    }
}
