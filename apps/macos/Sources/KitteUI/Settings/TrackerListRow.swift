import SwiftUI

/// "Update the tracker list automatically" (Figma 201:24972, 201:24170):
/// Body, the caption "Updated <date>" (Caption, text/tertiary) or, after a
/// failed check, "Couldn't update · last updated <date>" in status/danger;
/// the toggle (on by default) 10 to the right; padding 4/0. Without the
/// list's facts yet the caption is empty.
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
            captionColor: caption?.isFailure == true ? Palette.danger : Palette.textTertiary, spacing: 10
        )
        .frame(width: 616)
        .task { await model.loadTrackerListInfo() }
    }
}
