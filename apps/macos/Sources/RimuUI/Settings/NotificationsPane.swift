import AppKit
import RimuCore
import SwiftUI

/// The Notifications pane (Figma 121:9338): "Message previews" and "Unread
/// count in the dock", a divider, "ACCOUNTS", then one row per account (icon,
/// name, toggle); the rows of each group are 14 apart (`SettingsRows`). When the system does not allow Rimu's notifications, an
/// Info banner says so above the rows, with "Open" for System Settings.
struct NotificationsPane: View {
    /// The banner shown when notifications are off in System Settings.
    static let offBanner: BannerContent = BannerContent(
        kind: .info, title: "Notifications are off in System Settings", detail: "Turn them on to get banners.", action: "Open")
    /// System Settings › Notifications.
    static let systemSettingsURL: URL? = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")

    /// The main window model (accounts, badge refresh).
    let model: AppModel
    /// The preferences.
    @Bindable var settings: NotificationSettings

    /// The pane.
    var body: some View {
        SettingsPanel(title: SettingsPane.notifications.title) {
            if model.notifier.authorization == .denied {
                StatusBanner(content: Self.offBanner) {
                    if let url = Self.systemSettingsURL {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            SettingsRows(spacing: 14) {
                ToggleRow(title: "Message previews", isOn: $settings.showsPreview)
                ToggleRow(
                    title: "Unread count in the dock",
                    isOn: Binding(
                        get: { settings.showsDockBadge },
                        set: { value in
                            settings.showsDockBadge = value
                            model.refreshBadge()
                        }
                    ))
            }
            SettingsDivider()
            Text("ACCOUNTS")
                .font(Typography.section)
                .tracking(Typography.sectionTracking)
                .foregroundStyle(Palette.textTertiary)
                .frame(height: Metrics.scaled(14))
            SettingsRows(spacing: 14) {
                ForEach(Array(model.sidebar.accounts.enumerated()), id: \.element.id) { index, account in
                    ToggleRow(
                        title: AccountText.name(of: account),
                        dotIndex: index,
                        isOn: Binding(
                            get: { settings.notifies(account.id) },
                            set: { value in
                                let id: Int64 = account.id
                                Task { await model.setNotifications(value, for: id) }
                            }
                        ))
                }
            }
        }
    }
}

/// A plain toggle row (Figma Notifications rows): padding 4 vertically, 10
/// apart; an optional account icon, the title (Body, text/primary, filling)
/// and the toggle.
struct ToggleRow: View {
    /// The title.
    let title: String
    /// The account's position for its icon, if the row is an account.
    var dotIndex: Int?
    /// The value.
    @Binding var isOn: Bool

    /// Dot, title, toggle.
    var body: some View {
        HStack(spacing: 10) {
            if let dotIndex {
                AccountIconView(index: dotIndex)
            }
            Text(title)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: Metrics.scaled(18))
            RimuToggle(isOn: $isOn, label: title)
        }
        .padding(.vertical, 4)
    }
}
