import SwiftUI

/// Tells the model while the Settings window has the keyboard
/// (`SettingsModel.isInFront`): what fails of an Undo given there shows there.
struct SettingsFrontTracker: ViewModifier {
    /// The Settings model.
    let settings: SettingsModel
    /// Watches the window.
    @State private var keyObserver: WindowKeyObserver = WindowKeyObserver()

    /// Watch the window the content is in.
    ///
    /// - Parameter content: The Settings content.
    /// - Returns: The content.
    func body(content: Content) -> some View {
        content
            .background(WindowReader { [settings, keyObserver] window in
                keyObserver.attach(to: window) { [weak settings] isKey in settings?.isInFront = isKey }
            })
            // Still attached: the window can come back with this content.
            .onDisappear { settings.isInFront = false }
    }
}
