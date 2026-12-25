import SwiftUI

/// The tracker list's row in Settings › Remote content: "Update the tracker
/// list automatically" (Figma "Settings · Remote content, checkbox"), or,
/// once a check has told that this build has no address to update the list
/// from, "Tracker list" without a checkbox (`BuiltInTrackerListRow`).
struct TrackerListRow: View {
    /// The window model (the list's facts).
    let model: AppModel
    /// The preference.
    @Bindable var privacy: PrivacySettings

    /// The row that fits the build.
    var body: some View {
        Group {
            if model.trackerListHasAddress == false {
                BuiltInTrackerListRow(caption: model.trackerList.map { TrackerListText.fixedCaption($0) } ?? "")
            } else {
                updatesRow
            }
        }
        .frame(width: 616)
        .task { await model.loadTrackerListInfo() }
        .onChange(of: privacy.updatesTrackerListAutomatically) { _, isOn in
            // While updates were off nothing asked the core whether it has an address.
            if isOn && model.trackerListHasAddress == nil {
                Task { await model.refreshTrackerList() }
            }
        }
    }

    /// The checkbox (on by default), 10 before the title (Body) over the
    /// caption "Updated <date>" (Caption, text/tertiary) or, after a failed
    /// check, "Couldn't update · last updated <date>" in status/danger;
    /// padding 4/0. Without the list's facts yet the caption is empty.
    private var updatesRow: some View {
        let caption: TrackerListCaption? = model.trackerList.map {
            TrackerListText.caption($0, updatesAutomatically: privacy.updatesTrackerListAutomatically)
        }
        return SettingsRow(
            title: "Update the tracker list automatically", caption: caption?.text ?? "",
            isOn: $privacy.updatesTrackerListAutomatically,
            captionColor: caption?.isFailure == true ? Palette.danger : Palette.textTertiary
        )
    }
}

/// "Tracker list" over "Built in · <date>" (Figma "Settings · Remote content,
/// built-in list"): Body, text/primary, and Caption, text/tertiary, 2 apart;
/// padding 4/0, as high as the row with the checkbox.
struct BuiltInTrackerListRow: View {
    /// The caption; empty until the list's facts are read.
    let caption: String

    /// Title and caption.
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            CheckboxTitle(text: "Tracker list")
            Text(caption)
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .foregroundStyle(Palette.textTertiary)
                .frame(minHeight: Metrics.scaled(14))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
