import SwiftUI

/// "Search by meaning" in Settings › General (Figma 392:46012, 392:46048,
/// 392:46085): the label (Body, text/primary) and the toggle 16 to its
/// right, 36 high. While the model downloads a caption sits 2 under the
/// label ("Downloading model · 198 MB of 487 MB", Caption, text/tertiary)
/// and the row is 42 high; after a failed download the caption is
/// "Couldn't download the model" in status/danger with a "Retry" link
/// (Caption, text/accent) 8 to its right.
struct SearchByMeaningRow: View {
    /// The window model (the choice and the download's state).
    let model: AppModel

    /// Label, caption and toggle.
    var body: some View {
        let row: SearchByMeaningRowState = model.searchByMeaningRow
        let state: SearchModelState? = row.state
        let caption: String? = SearchModelText.caption(state)
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(SearchModelText.title)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .frame(height: Metrics.scaled(18))
                if let caption {
                    HStack(spacing: 8) {
                        Text(caption)
                            .font(Typography.caption)
                            .tracking(Typography.captionTracking)
                            .monospacedDigit()
                            .foregroundStyle(state == .failed ? Palette.danger : Palette.textTertiary)
                            .lineLimit(1)
                        if state == .failed {
                            Button(SearchModelText.retry) { model.retrySearchModelDownload() }
                                .buttonStyle(.plain)
                                .font(Typography.caption)
                                .tracking(Typography.captionTracking)
                                .foregroundStyle(Palette.textAccent)
                        }
                    }
                    .frame(height: Metrics.scaled(14))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            RimuToggle(
                isOn: Binding(
                    get: { row.isOn },
                    set: { model.setSearchByMeaning($0) }
                ), label: SearchModelText.title)
        }
        .frame(height: Metrics.scaled(caption == nil ? 36 : 42))
    }
}
