import ShideCore
import SwiftUI

/// The header fields of compose: From (with several accounts), To, Cc, Bcc, Subject.
///
/// A seam for address autocomplete: the address rows are where suggestions go.
struct ComposeFields: View {
    /// The draft.
    let model: ComposeModel
    /// The window's field focus.
    var focus: FocusState<ComposeFieldFocus?>.Binding

    /// The rows, separated by hairlines.
    var body: some View {
        VStack(spacing: 0) {
            if model.accounts.count > 1 {
                row(label: "From") {
                    Picker("From", selection: accountBinding) {
                        ForEach(model.accounts, id: \.id) { account in
                            Text(account.displayName.isEmpty ? account.email : "\(account.displayName) <\(account.email)>")
                                .tag(account.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }
            }
            addressRow(.to, label: "To")
            addressRow(.cc, label: "Cc")
            addressRow(.bcc, label: "Bcc")
            row(label: "Subject") {
                TextField("Subject", text: subjectBinding)
                    .textFieldStyle(.plain)
                    .focused(focus, equals: .subject)
            }
        }
        .font(Typography.body)
        .padding(.horizontal, 16)
    }

    /// One labelled row with a bottom hairline.
    ///
    /// - Parameters:
    ///   - label: The field label.
    ///   - content: The field.
    /// - Returns: The row.
    private func row<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(label)
                    .foregroundStyle(Palette.textTertiary)
                    .frame(width: 56, alignment: .leading)
                content()
                Spacer(minLength: 0)
            }
            .padding(.vertical, 7)
            Rectangle()
                .fill(Palette.borderSubtle)
                .frame(height: 1)
        }
    }

    /// An address row with its validation message.
    ///
    /// - Parameters:
    ///   - field: Which field.
    ///   - label: Its label.
    /// - Returns: The row.
    private func addressRow(_ field: AddressField, label: String) -> some View {
        row(label: label) {
            VStack(alignment: .leading, spacing: 2) {
                TextField("", text: addressBinding(field), prompt: Text("name@example.com, …"))
                    .textFieldStyle(.plain)
                    .focused(focus, equals: ComposeFieldFocus(field))
                    .accessibilityLabel(label)
                let invalid: [String] = model.invalidEntries(in: field)
                if !invalid.isEmpty {
                    Text("Not an address: \(invalid.joined(separator: ", "))")
                        .font(Typography.caption)
                        .foregroundStyle(Palette.danger)
                }
            }
        }
    }

    /// The text of an address field.
    ///
    /// - Parameter field: Which field.
    /// - Returns: A binding through the model.
    private func addressBinding(_ field: AddressField) -> Binding<String> {
        Binding(get: { model.addresses(field) }, set: { model.setAddresses(field, $0) })
    }

    /// The subject.
    private var subjectBinding: Binding<String> {
        Binding(get: { model.draft.subject }, set: { model.setSubject($0) })
    }

    /// The sending account.
    private var accountBinding: Binding<Int64> {
        Binding(get: { model.draft.accountID }, set: { model.setAccount($0) })
    }
}

/// Which compose field has the keyboard (the body is an AppKit view and not listed).
enum ComposeFieldFocus: Hashable {
    /// `To`.
    case to
    /// `Cc`.
    case cc
    /// `Bcc`.
    case bcc
    /// The subject.
    case subject

    /// The focus value for an address field.
    ///
    /// - Parameter field: The field.
    init(_ field: AddressField) {
        switch field {
        case .to:
            self = .to
        case .cc:
            self = .cc
        case .bcc:
            self = .bcc
        }
    }
}
