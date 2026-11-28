import ShideCore
import SwiftUI

/// The Settings window (`⌘,`), after the Figma "Settings" frames: a 212 pt
/// sidebar of panes and a panel. Only the Notifications pane is built; the
/// other panes are listed as "Later".
public struct SettingsView: View {
    /// The app's launcher, which owns the window model.
    let launcher: AppLauncher

    /// Create the view.
    ///
    /// - Parameter launcher: The app's launcher.
    public init(launcher: AppLauncher) {
        self.launcher = launcher
    }

    /// Sidebar and the Notifications panel.
    public var body: some View {
        HStack(spacing: 0) {
            sidebar
            Group {
                if let model = launcher.model {
                    NotificationsPane(model: model, settings: model.notificationSettings)
                } else {
                    EmptyStateView(icon: .settings, title: "Settings are available once mail is open")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Palette.surface)
        }
        .frame(width: 900, height: 592)
        .tint(Palette.accent)
    }

    /// The panes: Notifications (built), the rest later.
    private var sidebar: some View {
        VStack(spacing: 1) {
            SidebarItem(title: "Notifications", count: 0, isSelected: true, action: {}) {
                IconView(.bell, color: Palette.textPrimary)
            }
            ForEach(Self.laterPanes, id: \.title) { pane in
                SidebarItem(title: pane.title, count: 0, isSelected: false, tooltip: "\(pane.title) settings come later", action: {}) {
                    IconView(pane.icon)
                }
                .overlay(alignment: .trailing) {
                    Text("Later")
                        .font(Typography.caption)
                        .tracking(Typography.captionTracking)
                        .foregroundStyle(Palette.textTertiary)
                        .padding(.trailing, 8)
                }
                .disabled(true)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 12)
        .padding(.horizontal, 8)
        .frame(width: 212)
        .frame(maxHeight: .infinity)
        .background(Palette.sidebar)
        .overlay(alignment: .trailing) {
            Rectangle().fill(Palette.borderSubtle).frame(width: 1)
        }
    }

    /// The panes not built yet, in the design's order.
    static let laterPanes: [(title: String, icon: Icon)] = [
        ("Accounts", .mail), ("Shortcuts", .keyboard), ("Appearance", .sun), ("Content policy", .shield),
    ]
}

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

/// A Figma settings row: title (Body) over a caption (Caption, tertiary),
/// the toggle at right, padding 4, 16 apart.
struct SettingsRow: View {
    /// The title.
    let title: String
    /// The caption.
    let caption: String
    /// The value.
    @Binding var isOn: Bool

    /// Title, caption and toggle.
    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                Text(caption)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ShideToggle(isOn: $isOn, label: title)
        }
        .padding(.vertical, 4)
    }
}
