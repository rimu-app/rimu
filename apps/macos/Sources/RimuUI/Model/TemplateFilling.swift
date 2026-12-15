import Foundation
import RimuCore

/// What a template is turned into for one message: the text to insert, the
/// subject to offer and which fields stayed unfilled.
public struct FilledTemplate: Equatable, Sendable {
    /// The text to put at the cursor.
    public let markdown: String
    /// The subject, for a message that has none.
    public let subject: String
    /// The fields about the person written to that have no value yet
    /// (nobody is in To): they stay in the text and are filled when the
    /// first person is added.
    public let waiting: [TemplateField]
}

/// Working out the values of a message's fields and filling a template with them.
public enum TemplateFilling {
    /// Turn a template into the text and subject for one message. This is
    /// the one place a template becomes message text.
    ///
    /// - Parameters:
    ///   - template: The template.
    ///   - values: The values of the fields that can be filled now.
    /// - Returns: The filled text and subject, and the fields about the
    ///   person written to that are left for later.
    public static func fill(_ template: TemplateInfo, with values: TemplateFieldValues) -> FilledTemplate {
        let both: String = template.subject + "\n" + template.markdown
        return FilledTemplate(
            markdown: TemplateFields.fill(template.markdown, with: values),
            subject: TemplateFields.fill(template.subject, with: values),
            waiting: TemplateFields.unfilled(in: both, with: values).filter(\.isTheirs))
    }

    /// The values of the sender's fields and the date.
    ///
    /// - Parameters:
    ///   - displayName: The name of the account or address the message is sent from.
    ///   - address: That address.
    ///   - service: Works out the first name.
    ///   - now: Today.
    /// - Returns: "my first name", "my full name" and "date", each when known.
    public static func myValues(
        displayName: String, address: String, service: TemplatesService, now: Date = Date()
    ) -> TemplateFieldValues {
        let full: String = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name: RecipientNameInfo = service.recipientName(
            displayName: full.isEmpty ? nil : full, address: address, answeredMarkdown: nil)
        // The person's own name is theirs to write: it is used as it is even
        // when it does not read as a personal name.
        let first: String = name.first ?? full.split(separator: " ").first.map(String.init) ?? ""
        return TemplateFieldValues([
            .myFirstName: first, .myFullName: full.isEmpty ? (name.full ?? "") : full,
            .date: TemplateFields.dateText(now),
        ])
    }

    /// The values of the fields about the person written to.
    ///
    /// - Parameters:
    ///   - displayName: The name on their address, if known.
    ///   - address: Their address.
    ///   - answered: In a reply, the text of the message being answered.
    ///   - service: Works out the names.
    /// - Returns: "first name", "full name" and "email address", each when known.
    public static func theirValues(
        displayName: String?, address: String, answered: String?, service: TemplatesService
    ) -> TemplateFieldValues {
        let name: RecipientNameInfo = service.recipientName(
            displayName: displayName, address: address, answeredMarkdown: answered)
        return TemplateFieldValues([
            .firstName: name.first ?? "", .fullName: name.full ?? "", .emailAddress: address,
        ])
    }

    /// The first entry of a To field: its address and the name written with it.
    ///
    /// - Parameter to: The field as typed ("Anna Petrova <anna@example.com>, b@example.com").
    /// - Returns: The first valid entry, or `nil` when the field has none.
    public static func firstRecipient(in to: String) -> (displayName: String?, address: String)? {
        for entry in to.components(separatedBy: CharacterSet(charactersIn: ",;\n")) {
            let trimmed: String = entry.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, let address = AddressList.parse(trimmed).addresses.first else {
                continue
            }
            guard let open = trimmed.lastIndex(of: "<") else {
                return (nil, address)
            }
            let name: String = trimmed[..<open].trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"")))
            return (name.isEmpty ? nil : name, address)
        }
        return nil
    }

    /// The message a reply answers, taken from the reply's own text: its
    /// quoted lines with one level of quoting removed.
    ///
    /// - Parameter markdown: The reply draft's text.
    /// - Returns: The quoted message, or `nil` when the draft quotes nothing.
    public static func quotedMessage(in markdown: String) -> String? {
        var lines: [Substring] = []
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed: Substring = line.drop(while: { $0 == " " })
            guard trimmed.first == ">" else {
                continue
            }
            let rest: Substring = trimmed.dropFirst()
            lines.append(rest.first == " " ? rest.dropFirst() : rest)
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}
