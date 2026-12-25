/// A search operator that gets a filter chip, under its canonical name
/// (aliases such as `f:`, `folder:` or `since:` map to these, as in the
/// core's query parser).
public enum FilterOperator: CaseIterable, Equatable, Sendable {
    /// `from:` (alias `f:`).
    case from
    /// `to:` (alias `t:`).
    case to
    /// `cc:`.
    case cc
    /// `bcc:`.
    case bcc
    /// `subject:` (alias `s:`).
    case subject
    /// `body:`.
    case body
    /// `attachment:` (alias `att:`).
    case attachment
    /// `filename:` (alias `file:`).
    case filename
    /// `has:attachment`.
    case has
    /// `in:` (alias `folder:`).
    case inFolder
    /// `label:`.
    case label
    /// `account:`.
    case account
    /// `after:` (aliases `since:`, `newer:`).
    case after
    /// `before:` (aliases `until:`, `older:`).
    case before
    /// `newer_than:`.
    case newerThan
    /// `older_than:`.
    case olderThan
    /// `larger:` (alias `size:`).
    case larger
    /// `smaller:`.
    case smaller
    /// `is:`.
    case isFlag

    /// The canonical name, without the colon.
    public var name: String {
        switch self {
        case .from: return "from"
        case .to: return "to"
        case .cc: return "cc"
        case .bcc: return "bcc"
        case .subject: return "subject"
        case .body: return "body"
        case .attachment: return "attachment"
        case .filename: return "filename"
        case .has: return "has"
        case .inFolder: return "in"
        case .label: return "label"
        case .account: return "account"
        case .after: return "after"
        case .before: return "before"
        case .newerThan: return "newer_than"
        case .olderThan: return "older_than"
        case .larger: return "larger"
        case .smaller: return "smaller"
        case .isFlag: return "is"
        }
    }

    /// Whether clicking its chip selects the value and opens the value list
    /// (people, dates, ages, sizes, folders, accounts, flags); otherwise the click only
    /// selects the token (`has:attachment` and the free-text operators).
    public var opensValueList: Bool {
        switch self {
        case .from, .to, .cc, .bcc, .inFolder, .label, .account, .after, .before, .newerThan, .olderThan, .larger, .smaller,
            .isFlag:
            return true
        case .subject, .body, .attachment, .filename, .has:
            return false
        }
    }

    /// Whether parentheses after it make a group (`from:(anna OR bob)`): the
    /// operators that search text. After the others they are part of the value.
    var takesGroup: Bool {
        switch self {
        case .from, .to, .cc, .bcc, .subject, .body, .attachment, .filename:
            return true
        case .has, .inFolder, .label, .account, .after, .before, .newerThan, .olderThan, .larger, .smaller, .isFlag:
            return false
        }
    }

    /// Whether its value is a person, looked up in the mail history.
    var takesPerson: Bool {
        switch self {
        case .from, .to, .cc, .bcc:
            return true
        case .subject, .body, .attachment, .filename, .has, .inFolder, .label, .account, .after, .before, .newerThan, .olderThan,
            .larger, .smaller, .isFlag:
            return false
        }
    }

    /// Whether the hint panel lists values for it: those a chip's click opens, and `has:`.
    var hasHintValues: Bool {
        opensValueList || self == .has
    }

    /// Whether it limits when the mail was sent, so the "after: any time"
    /// chip has nothing to add.
    var limitsDate: Bool {
        switch self {
        case .after, .before, .newerThan, .olderThan:
            return true
        case .from, .to, .cc, .bcc, .subject, .body, .attachment, .filename, .has, .inFolder, .label, .account, .larger, .smaller,
            .isFlag:
            return false
        }
    }

    /// The operator a typed (lower-case) prefix names, valid value or not.
    ///
    /// - Parameter prefix: The text before the colon, lower-cased.
    /// - Returns: The operator, or `nil`. `date:` and `on:` count as `after:`
    ///   here (they set it), so they hide the "after: any time" chip. The
    ///   prefix is arbitrary user text, so the last arm is a deliberate
    ///   fallback for an open domain.
    static func named(_ prefix: String) -> FilterOperator? {
        switch prefix {
        case "from", "f": return .from
        case "to", "t": return .to
        case "cc": return .cc
        case "bcc": return .bcc
        case "subject", "s": return .subject
        case "body": return .body
        case "attachment", "att": return .attachment
        case "filename", "file": return .filename
        case "has": return .has
        case "in", "folder": return .inFolder
        case "label": return .label
        case "account": return .account
        case "after", "since", "newer", "date", "on": return .after
        case "before", "until", "older": return .before
        case "newer_than": return .newerThan
        case "older_than": return .olderThan
        case "larger", "size": return .larger
        case "smaller": return .smaller
        case "is": return .isFlag
        default: return nil
        }
    }

    /// The operator a typed prefix stands for when its value is valid, as the
    /// core parses it (an invalid value makes the token plain text).
    ///
    /// - Parameters:
    ///   - prefix: The text before the colon, lower-cased.
    ///   - value: The value, without quotes.
    /// - Returns: The operator, or `nil` when the token is no chip operator.
    static func parsed(prefix: String, value: String) -> FilterOperator? {
        let lower: String = value.lowercased()
        guard prefix != "date", prefix != "on", let op = named(prefix), !value.trimmingCharacters(in: .whitespaces).isEmpty else {
            return nil
        }
        switch op {
        case .from, .to, .cc, .bcc, .subject, .body, .attachment, .filename, .inFolder, .label, .account:
            return op
        case .has:
            return ["attachment", "attachments", "att"].contains(lower) ? op : nil
        case .after, .before:
            return SearchFilterValues.isDate(lower) ? op : nil
        case .newerThan, .olderThan:
            return SearchFilterValues.isAge(lower) ? op : nil
        case .larger:
            // The core searches from one byte more, which the largest number has not.
            return SearchFilterValues.bytes(lower).map { $0 < UInt64.max } == true ? op : nil
        case .smaller:
            return SearchFilterValues.bytes(lower) != nil ? op : nil
        case .isFlag:
            return ["unread", "read", "starred", "flagged", "answered", "replied", "forwarded", "snoozed"].contains(lower) ? op : nil
        }
    }
}
