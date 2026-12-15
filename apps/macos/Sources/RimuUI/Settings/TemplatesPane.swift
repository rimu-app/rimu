import RimuCore
import SwiftUI

/// The Templates pane (Figma "Settings · Templates" 557:69795): "Texts you
/// write often. Insert one while writing a message." (Body, text/secondary)
/// over one bordered list (616 wide, radius 10, a 1 pt border/subtle, 1 pt
/// of padding inside it) of the templates by name, then the row "Add
/// template". Under the pointer a row shows "Edit" and "Remove"; a
/// double-click edits it. Remove applies at once and offers undo. With no
/// templates the list has only "Add template". The editor is the dialog
/// `TemplateEditorDialog`, drawn over the window.
struct TemplatesPane: View {
    /// The window model (the actions).
    let model: AppModel
    /// The templates.
    let templates: TemplatesModel

    /// The pane.
    var body: some View {
        SettingsPanel(title: SettingsPane.templates.title) {
            Text(TemplateText.paneLine)
                .font(Typography.body)
                .foregroundStyle(Palette.textSecondary)
                .frame(height: Metrics.scaled(18))
            list
        }
        .task { await templates.load() }
    }

    /// The templates and "Add template" in their bordered list.
    private var list: some View {
        VStack(spacing: 0) {
            ForEach(templates.templates, id: \.id) { template in
                TemplateRow(
                    template: template,
                    showsLinks: templates.snapshotHoveredID == template.id,
                    onEdit: { model.beginEditTemplate(template.id) },
                    onRemove: { Task { await model.removeTemplate(template.id) } })
            }
            Button {
                model.beginAddTemplate()
            } label: {
                HStack(spacing: 8) {
                    IconView(.plus, size: Metrics.scaled(14))
                        .frame(width: Metrics.scaled(14), height: Metrics.scaled(14))
                    Text(TemplateText.add)
                        .font(Typography.body)
                        .foregroundStyle(Palette.textSecondary)
                        .frame(height: Metrics.scaled(18))
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 8)
                .padding(.leading, 12)
                .frame(height: Metrics.scaled(34))
            }
            .buttonStyle(SettingsRowButtonStyle(normal: Palette.window, isSelected: false))
        }
        .padding(2)
        .frame(width: 616)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
    }
}

/// A template's row (Figma 557:69795 "Invoice received"; under the pointer
/// "Meeting follow-up"): 54 high with its 1 pt bottom border/subtle,
/// padding 10/14/10/12, 10 apart; the name (Body Medium, text/primary) 1
/// over the summary (Caption, text/tertiary). Under the pointer: bg/hover
/// and the links "Edit" and "Remove" (Body Medium, text/accent).
struct TemplateRow: View {
    /// The template.
    let template: TemplateInfo
    /// Whether the links show without the pointer (development snapshots).
    var showsLinks: Bool = false
    /// Opens the editor on the template.
    let onEdit: () -> Void
    /// Removes the template.
    let onRemove: () -> Void

    /// Whether the pointer is over the row.
    @State private var hovering: Bool = false

    /// The row with its bottom divider.
    var body: some View {
        let highlighted: Bool = hovering || showsLinks
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(template.name)
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textPrimary)
                    .frame(height: Metrics.scaled(18))
                Text(TemplateText.summary(of: template))
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
                    .frame(height: Metrics.scaled(14))
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if highlighted {
                link("Edit", action: onEdit)
                link("Remove", action: onRemove)
            }
        }
        .padding(.top, 10)
        .padding(.bottom, 11)
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .frame(height: Metrics.scaled(54))
        .background(highlighted ? Palette.hover : Color.clear)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: onEdit)
        .accessibilityAction(named: "Edit \(template.name)", onEdit)
        .accessibilityAction(named: "Remove \(template.name)", onRemove)
    }

    /// A text link of the row.
    ///
    /// - Parameters:
    ///   - title: "Edit" or "Remove".
    ///   - action: What it does.
    /// - Returns: The link.
    private func link(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Typography.bodyMedium)
                .foregroundStyle(Palette.textAccent)
                .frame(height: Metrics.scaled(18))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title) \(template.name)")
    }
}
