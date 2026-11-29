import ShideCore
import SwiftUI

/// The Notifications pane: previews, the dock badge, and notifications per
/// account; rows follow the Figma settings rows (title, caption, toggle).
struct NotificationsPane: View {
    /// The main window model (accounts, badge refresh).
    let model: AppModel
    /// The preferences.
    @Bindable var settings: NotificationSettings

    /// Padding 28/36, 20 apart.
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Notifications")
                    .font(Typography.title)
                    .tracking(Typography.titleTracking)
                    .foregroundStyle(Palette.textPrimary)
                SettingsRow(
                    title: "Show message preview",
                    caption: "Off: notifications say only “New message from <sender>”",
                    isOn: $settings.showsPreview
                )
                SettingsRow(
                    title: "Unread count in the dock",
                    caption: "The unread count of All inboxes; off keeps the dock quiet",
                    isOn: Binding(
                        get: { settings.showsDockBadge },
                        set: { value in
                            settings.showsDockBadge = value
                            model.refreshBadge()
                        }
                    )
                )
                Rectangle().fill(Palette.borderSubtle).frame(height: 1)
                Text("Accounts")
                    .font(Typography.section)
                    .tracking(Typography.sectionTracking)
                    .foregroundStyle(Palette.textTertiary)
                if model.sidebar.accounts.isEmpty {
                    Text("Add an account to choose its notifications.")
                        .font(Typography.callout)
                        .foregroundStyle(Palette.textSecondary)
                }
                ForEach(model.sidebar.accounts, id: \.id) { account in
                    SettingsRow(
                        title: account.displayName.isEmpty ? account.email : account.displayName,
                        caption: "New-mail alerts for \(account.email)",
                        isOn: Binding(
                            get: { settings.notifies(account.id) },
                            set: { value in
                                let id: Int64 = account.id
                                Task { await model.setNotifications(value, for: id) }
                            }
                        )
                    )
                }
                if model.notifier.authorization == .denied {
                    note
                }
            }
            .padding(.vertical, 28)
            .padding(.horizontal, 36)
        }
    }

    /// The note when notifications are not allowed (Figma's placeholder box style).
    private var note: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                IconView(.bell, size: 14)
                Text("Notifications are off for Shide")
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textPrimary)
            }
            Text("Allow them in System Settings › Notifications › Shide. The dock badge works either way.")
                .font(Typography.callout)
                .foregroundStyle(Palette.textSecondary)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.window, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
    }
}
