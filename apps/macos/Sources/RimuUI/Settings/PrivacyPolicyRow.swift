import SwiftUI

/// The last row of the General pane, "Privacy:" with the link "Privacy
/// Policy" (Body Medium, text/accent; Figma 714:99870), which opens the
/// policy in the browser. The App Store requires such a link in the app.
struct PrivacyPolicyRow: View {
    /// The policy on Rimu's website.
    static let address: String = "https://rimu.email/privacy/"

    /// Opens a page in the browser.
    let openURL: @MainActor (URL) -> Void

    /// Label and link.
    var body: some View {
        FormRow(title: "Privacy") {
            Button("Privacy Policy") {
                if let url = URL(string: Self.address) {
                    openURL(url)
                }
            }
            .buttonStyle(.plain)
            .font(Typography.bodyMedium)
            .foregroundStyle(Palette.textAccent)
            .lineLimit(1)
            .frame(height: Metrics.scaled(30))
            .accessibilityAddTraits(.isLink)
        }
    }
}
