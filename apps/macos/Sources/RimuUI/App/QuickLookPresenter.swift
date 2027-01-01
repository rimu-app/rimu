import Quartz
import QuickLook
import SwiftUI

/// Shows Quick Look over a window, and closes it with the window, which it
/// would otherwise outlive.
struct QuickLookPresenter: ViewModifier {
    /// The main window model.
    let model: AppModel
    /// The window.
    let host: QuickLookHost

    /// The content with its Quick Look panel.
    ///
    /// - Parameter content: The window's content.
    /// - Returns: The view.
    func body(content: Content) -> some View {
        content
            .quickLookPreview(file)
            .onDisappear {
                if model.quickLookWindowClosed(host), QLPreviewPanel.sharedPreviewPanelExists() {
                    QLPreviewPanel.shared().close()
                }
            }
    }

    /// The attachment shown; closing the panel clears it. The panel also
    /// writes back the file it was given, which changes nothing, and a panel
    /// that is not over this window any more has nothing to clear.
    private var file: Binding<URL?> {
        Binding(
            get: { model.quickLookFile(over: host) },
            set: { file in
                if file == nil, model.quickLookFile(over: host) != nil {
                    model.closeQuickLook()
                }
            })
    }
}
