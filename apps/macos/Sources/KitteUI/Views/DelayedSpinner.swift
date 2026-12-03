import SwiftUI

/// The body loading indicator (design answer 13): nothing for 0.3 s, then a
/// 16 pt spinner in text/tertiary. Most bodies are ready before it shows.
struct DelayedSpinner: View {
    /// How long to wait before showing the spinner.
    static let delay: Duration = .milliseconds(300)

    /// Whether the delay has passed.
    @State private var isShown: Bool = false

    /// The spinner, once shown.
    var body: some View {
        ZStack {
            if isShown {
                ProgressView()
                    .controlSize(.small)
                    .tint(Palette.textTertiary)
                    .frame(width: 16, height: 16)
            }
        }
        .frame(width: 16, height: 16)
        .task {
            try? await Task.sleep(for: Self.delay)
            isShown = true
        }
    }
}
