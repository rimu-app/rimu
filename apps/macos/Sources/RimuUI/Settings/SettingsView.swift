import RimuCore
import SwiftUI

/// The Settings window (`⌘,`), after the Figma "Settings" frames: 900x620,
/// bg/surface, no title bar (the lights sit on the sidebar's 52 pt row); a
/// 212 pt sidebar of panes and the selected pane's panel.
public struct SettingsView: View {
    /// The window's scene id (opened by Rimu › Settings…).
    public static let sceneID: String = "settings"

    /// The app's launcher, which owns the window model.
    let launcher: AppLauncher
    /// Places the traffic lights on the sidebar's 52 pt row, as in the main window.
    @State private var trafficLights: TrafficLights = TrafficLights.mainWindow()
    /// Closes this window (after the last account was removed).
    @Environment(\.dismissWindow) private var dismissWindow: DismissWindowAction

    /// Create the view.
    ///
    /// - Parameter launcher: The app's launcher.
    public init(launcher: AppLauncher) {
        self.launcher = launcher
    }

    /// Sidebar and panel.
    public var body: some View {
        Group {
            if let model = launcher.model {
                HStack(spacing: 0) {
                    SettingsSidebar(settings: model.settings)
                    pane(model)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .modifier(SettingsUndoKey(model: model))
                .modifier(SettingsFrontTracker(settings: model.settings))
                .overlay {
                    if let menu = model.rules.menu {
                        RuleMenuView(model: model, menu: menu)
                    }
                }
                .overlay {
                    if let form = model.settings.addressForm {
                        AddAddressDialog(model: model, form: form)
                    }
                }
                .overlay {
                    if let request = model.settings.removalRequest {
                        RemoveAccountDialog(
                            name: model.accountName(request.accountID) ?? "",
                            request: request,
                            onCancel: { model.settings.cancelRemoval() },
                            onRemove: { confirmRemoval(model, keepsDrafts: $0) }
                        )
                    }
                }
                .overlay {
                    if let form = model.encryption.importForm {
                        ImportPgpKeyDialog(model: model, form: form)
                    }
                }
                .overlay {
                    if let form = model.encryption.exportForm {
                        ExportPgpKeyDialog(model: model, form: form)
                    }
                }
                .overlay {
                    if model.encryption.removalCandidate != nil {
                        RemovePgpKeyDialog(
                            onCancel: { model.cancelPgpKeyRemoval() },
                            onRemove: { Task { await model.removePgpKey() } }
                        )
                    }
                }
                .overlay {
                    if let request = model.backup.importRequest {
                        ImportBackupDialog(model: model, request: request)
                    }
                }
                .overlay {
                    if let editor = model.rules.editor {
                        RuleEditorDialog(model: model, editor: editor)
                    }
                }
                .overlay {
                    if let editor = model.templates.editor {
                        TemplateEditorDialog(model: model, editor: editor)
                    }
                }
                // Above the dialogs: a rule that could not be saved keeps its editor open.
                .overlay(alignment: .bottom) {
                    UndoBar(model: model, place: .settings)
                }
            } else {
                EmptyStateView(icon: .settings, title: "Settings are available once mail is open")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.surface)
        .ignoresSafeArea(.container, edges: .top)
        // 632 below the hidden title bar's 28 pt safe area: a 900x660 window.
        .frame(width: 900, height: 632)
        .background(WindowReader { window in trafficLights.attach(to: window) })
        .tint(Palette.accent)
    }

    /// Remove the account the dialog asks about; after the last one, close
    /// Settings (onboarding opens from the main window).
    ///
    /// - Parameters:
    ///   - model: The window model.
    ///   - keepsDrafts: Whether its open drafts are kept in the account the dialog names.
    private func confirmRemoval(_ model: AppModel, keepsDrafts: Bool) {
        Task {
            switch await model.confirmRemoval(keepsDrafts: keepsDrafts) {
            case .removedLast:
                dismissWindow(id: Self.sceneID)
            case .removed, .failed, .notRemoved:
                return
            }
        }
    }

    /// The selected pane.
    ///
    /// - Parameter model: The window model.
    /// - Returns: The pane's view.
    @ViewBuilder
    private func pane(_ model: AppModel) -> some View {
        switch model.settings.pane {
        case .general:
            GeneralPane(model: model)
        case .accounts:
            AccountsPane(model: model)
        case .rules:
            RulesPane(model: model, rules: model.rules, blocked: model.blockedSenders)
        case .templates:
            TemplatesPane(model: model, templates: model.templates)
        case .shortcuts:
            ShortcutsPane(model: model)
        case .appearance:
            AppearancePane(model: model)
        case .reading:
            ReadingPane(model: model)
        case .notifications:
            NotificationsPane(model: model, settings: model.notificationSettings)
        case .remoteContent:
            RemoteContentPane(model: model, senders: model.remoteSenders)
        case .translation:
            TranslationPane(model: model, translation: model.translation)
        }
    }
}

/// The Settings sidebar: 212 wide, bg/sidebar, a 1 pt right border/subtle,
/// padding 8 at the sides, items 1 apart under a 52 pt row for the traffic
/// lights.
struct SettingsSidebar: View {
    /// The pane selection.
    let settings: SettingsModel

    /// The items.
    var body: some View {
        VStack(spacing: 1) {
            Color.clear.frame(height: 52)
            ForEach(SettingsPane.allCases, id: \.self) { pane in
                item(pane)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(width: 212)
        .frame(maxHeight: .infinity)
        .background(Palette.sidebar)
        .overlay(alignment: .trailing) {
            Rectangle().fill(Palette.borderSubtle).frame(width: 1)
        }
    }

    /// One pane's sidebar item.
    ///
    /// - Parameter pane: The pane.
    /// - Returns: The item.
    private func item(_ pane: SettingsPane) -> some View {
        SidebarItem(
            title: pane.title, count: 0, isSelected: settings.pane == pane, tooltip: pane.title,
            action: { settings.select(pane) },
            leading: { IconView(pane.icon) }
        )
    }
}

/// A Settings panel: padding 28/36/28/36, 20 apart, the pane title (Title,
/// text/primary) over the content; scrolls when taller than the window.
struct SettingsPanel<Content: View>: View {
    /// The pane title.
    let title: String
    /// The pane content.
    @ViewBuilder let content: () -> Content

    /// Title and content.
    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 20) {
                Text(title)
                    .font(Typography.title)
                    .tracking(Typography.titleTracking)
                    .foregroundStyle(Palette.textPrimary)
                    .frame(height: Metrics.scaled(22))
                content()
            }
            .frame(width: 616, alignment: .leading)
            .padding(.vertical, 28)
            .padding(.horizontal, 36)
        }
        .scrollIndicators(.automatic)
    }
}

/// A 1 pt border/subtle divider between settings sections.
struct SettingsDivider: View {
    /// The line.
    var body: some View {
        Rectangle().fill(Palette.borderSubtle).frame(height: 1)
    }
}
