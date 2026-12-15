import SwiftUI

/// "Search by meaning" in Settings › General: a form row without a label,
/// under "Show mail in Spotlight" in the "Search:" group: the checkbox
/// with its title. While the model downloads a caption sits 4 under the
/// title, starting where the title does ("Downloading model · 198 MB of
/// 487 MB", Caption, text/tertiary); after a failed download the caption
/// is "Couldn't download the model" in status/danger with a "Retry" link
/// (Caption, text/accent) 8 to its right.
struct SearchByMeaningRow: View {
    /// The window model (the choice and the download's state).
    let model: AppModel

    /// Checkbox and caption.
    var body: some View {
        let row: SearchByMeaningRowState = model.searchByMeaningRow
        let state: SearchModelState? = row.state
        let caption: String? = SearchModelText.caption(state)
        FormRow(title: "", controlHeight: CheckboxLook.lineHeight) {
            VStack(alignment: .leading, spacing: 4) {
                RimuCheckbox(
                    SearchModelText.title,
                    isOn: Binding(
                        get: { row.isOn },
                        set: { model.setSearchByMeaning($0) }
                    ))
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
                    .padding(.leading, CheckboxLook.titleInset)
                }
            }
        }
    }
}
