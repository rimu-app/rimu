import SwiftUI

/// "Update the tracker list automatically" (Figma "Settings · Remote
/// content, checkbox"): the checkbox (on by default), 10 before the title
/// (Body) over the caption "Updated <date>" (Caption, text/tertiary) or,
/// after a failed check, "Couldn't update · last updated <date>" in
/// status/danger; padding 4/0. Without the list's facts yet the caption is
/// empty.
struct TrackerListRow: View {
    /// The window model (the list's facts).
    let model: AppModel
    /// The preference.
    @Bindable var privacy: PrivacySettings

    /// The row.
    var body: some View {
        let caption: TrackerListCaption? = model.trackerList.map {
            TrackerListText.caption($0, updatesAutomatically: privacy.updatesTrackerListAutomatically)
        }
        SettingsRow(
            title: "Update the tracker list automatically", caption: caption?.text ?? "",
            isOn: $privacy.updatesTrackerListAutomatically,
            captionColor: caption?.isFailure == true ? Palette.danger : Palette.textTertiary
        )
        .frame(width: 616)
        .task { await model.loadTrackerListInfo() }
    }
}
