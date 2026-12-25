import SwiftUI

/// The message list while there is no account (Figma "No account yet"): the
/// title (Headline, text/primary, 18 high) 8 over the primary button "Add
/// Account", centred in the list.
struct NoAccountView: View {
    /// Opens the Add Account window, or brings it forward.
    let onAdd: () -> Void

    /// Title and button.
    var body: some View {
        VStack(spacing: 8) {
            Text("No account yet")
                .font(Typography.headline)
                .foregroundStyle(Palette.textPrimary)
                .frame(height: Metrics.scaled(18))
            RimuButton(title: "Add Account", kind: .primary, action: onAdd)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
