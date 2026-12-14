import RimuCore
import SwiftUI

/// The Activity filter bar (Figma "Filter bar"): padding 4/20/12/20, 12
/// apart, a 1 pt border/subtle line below. The All / Running / Errors
/// segments (built like the Mode segments; "Errors" carries the error count
/// in Caption status/danger when above zero), the account filter button with
/// the standard menu, and the "Copy log" link on the right.
struct ActivityFilterBar: View {
    /// The log (filters and the error count).
    @Bindable var log: ActivityLog
    /// The accounts for the account menu.
    let accounts: [AccountInfo]
    /// Copies the visible log.
    let onCopy: () -> Void

    /// The bar.
    var body: some View {
        HStack(spacing: 12) {
            segments
            accountFilter
            Spacer(minLength: 0)
            Button(action: onCopy) {
                Text("Copy log")
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textAccent)
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 4)
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
    }

    /// The segmented control: 30 high, padding 2, 2 apart, radius 8, bg/inset.
    private var segments: some View {
        HStack(spacing: 2) {
            ForEach(ActivityFilter.allCases, id: \.self) { filter in
                let selected: Bool = log.filter == filter
                Button {
                    log.filter = filter
                } label: {
                    HStack(spacing: 6) {
                        Text(filter.title)
                            .font(selected ? Typography.bodyMedium : Typography.body)
                        if filter == .errors && log.errorCount > 0 {
                            Text(ActivityFormat.count(UInt64(log.errorCount)))
                                .font(Typography.caption)
                                .tracking(Typography.captionTracking)
                                .foregroundStyle(Palette.danger)
                        }
                    }
                }
                .buttonStyle(ModeSegmentStyle(isSelected: selected))
                .shadow(color: selected ? .black.opacity(0.08) : .clear, radius: 1, y: 1)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(2)
        .frame(height: Metrics.scaled(30))
        .background(Palette.inset, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    /// "All accounts" or the account's name with a chevron (padding 5/8/5/10,
    /// 6 apart, a 1 pt border/control outline, radius 6), opening the standard menu.
    private var accountFilter: some View {
        Menu {
            Button("All accounts") {
                log.accountFilter = nil
            }
            ForEach(accounts, id: \.id) { account in
                Button(AccountText.name(of: account)) {
                    log.accountFilter = account.id
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(accountTitle)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                IconView(.chevronDown, size: Metrics.scaled(14), color: Palette.textTertiary)
            }
            .padding(.top, 5)
            .padding(.bottom, 5)
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .frame(height: Metrics.scaled(30))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.borderControl, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    /// The account filter's title.
    private var accountTitle: String {
        guard let id = log.accountFilter, let account = accounts.first(where: { $0.id == id }) else {
            return "All accounts"
        }
        return AccountText.name(of: account)
    }
}
