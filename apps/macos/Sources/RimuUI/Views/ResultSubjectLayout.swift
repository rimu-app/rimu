import SwiftUI

/// A search result's subject line: the subject, then the folder at the right
/// edge. The folder takes what it needs up to 40% of the line, the subject the rest.
struct ResultSubjectLayout: Layout {
    /// The most of the line the folder takes.
    static let folderShare: CGFloat = 0.4
    /// Between the subject and the folder.
    let gap: CGFloat

    /// The widths of the subject and the folder.
    ///
    /// - Parameters:
    ///   - line: The width of the line.
    ///   - folder: The width the folder needs within its share.
    ///   - gap: The room between them.
    /// - Returns: The two widths; none is negative.
    static func widths(line: CGFloat, folder: CGFloat, gap: CGFloat) -> (subject: CGFloat, folder: CGFloat) {
        let folder: CGFloat = min(folder, line * folderShare)
        return (max(0, line - folder - gap), folder)
    }

    /// The offered width, or what both need when none is offered.
    ///
    /// - Parameters:
    ///   - proposal: The offered size.
    ///   - subviews: The subject and the folder.
    ///   - cache: Unused.
    /// - Returns: The size.
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes: [CGSize] = subviews.map { $0.sizeThatFits(.unspecified) }
        let needed: CGFloat = sizes.map(\.width).reduce(0, +) + gap
        return CGSize(width: proposal.width ?? needed, height: sizes.map(\.height).max() ?? 0)
    }

    /// Place the subject at the leading edge and the folder at the trailing one, centred on the line.
    ///
    /// - Parameters:
    ///   - bounds: The line.
    ///   - proposal: The offered size.
    ///   - subviews: The subject and the folder.
    ///   - cache: Unused.
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subject = subviews.first, let folder = subviews.dropFirst().first else {
            return
        }
        let offered: ProposedViewSize = ProposedViewSize(width: bounds.width * Self.folderShare, height: bounds.height)
        let widths: (subject: CGFloat, folder: CGFloat) = Self.widths(
            line: bounds.width, folder: folder.sizeThatFits(offered).width, gap: gap)
        subject.place(
            at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
            proposal: ProposedViewSize(width: widths.subject, height: bounds.height))
        folder.place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: offered)
    }
}
