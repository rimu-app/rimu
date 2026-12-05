import Foundation
import RimuCore

/// The wording of mail rules: what the editor's menus list and what a
/// rule's row says about it.
public enum RuleText {
    /// The fields of the editor's field menu, in order.
    public static let fields: [RuleField] = [.from, .toOrCc, .subject, .body, .attachmentName, .hasAttachment]

    /// The match modes of the editor's mode menu, in order.
    public static let modes: [RuleMatchMode] = [.all, .any]

    /// A field's name in the menu and in a summary.
    ///
    /// - Parameter field: The field.
    /// - Returns: "From", "To or Cc", …
    public static func title(of field: RuleField) -> String {
        switch field {
        case .from: return "From"
        case .toOrCc: return "To or Cc"
        case .subject: return "Subject"
        case .body: return "Body"
        case .attachmentName: return "Attachment name"
        case .hasAttachment: return "Has attachment"
        }
    }

    /// A test's name in the menu.
    ///
    /// - Parameter test: The test.
    /// - Returns: "contains", "doesn't contain", "is", "yes" or "no".
    public static func title(of test: RuleTest) -> String {
        switch test {
        case .contains: return "contains"
        case .doesNotContain: return "doesn't contain"
        case .is: return "is"
        case .yes: return "yes"
        case .no: return "no"
        }
    }

    /// A match mode's name in the menu.
    ///
    /// - Parameter mode: The mode.
    /// - Returns: "All match" or "Any matches".
    public static func title(of mode: RuleMatchMode) -> String {
        switch mode {
        case .all: return "All match"
        case .any: return "Any matches"
        }
    }

    /// An action's name in the menu.
    ///
    /// - Parameter kind: The action.
    /// - Returns: "Add label", "Skip Inbox", …
    public static func title(of kind: RuleActionKind) -> String {
        switch kind {
        case .addLabel: return "Add label"
        case .skipInbox: return "Skip Inbox"
        case .moveTo: return "Move to folder"
        case .markRead: return "Mark as read"
        case .star: return "Star"
        case .moveToTrash: return "Move to Trash"
        case .markSpam: return "Mark as spam"
        case .dontNotify: return "Don't notify"
        }
    }

    /// The tests a field can be put to, in menu order (the core's
    /// `ruleFieldTests(field:)`, without crossing the bridge).
    ///
    /// - Parameter field: The field.
    /// - Returns: contains and doesn't contain, with "is" for the address fields; yes and no for Has attachment.
    public static func tests(for field: RuleField) -> [RuleTest] {
        switch field {
        case .from, .toOrCc:
            return [.contains, .doesNotContain, .is]
        case .subject, .body, .attachmentName:
            return [.contains, .doesNotContain]
        case .hasAttachment:
            return [.yes, .no]
        }
    }

    /// Whether a test compares against typed text (its row has a text field).
    ///
    /// - Parameter test: The test.
    /// - Returns: `false` for yes and no.
    public static func takesText(_ test: RuleTest) -> Bool {
        switch test {
        case .contains, .doesNotContain, .is:
            return true
        case .yes, .no:
            return false
        }
    }

    /// Whether an action names a label or folder (its row has a value pop-up).
    ///
    /// - Parameter kind: The action.
    /// - Returns: `true` for Add label and Move to folder.
    public static func takesMailbox(_ kind: RuleActionKind) -> Bool {
        switch kind {
        case .addLabel, .moveTo:
            return true
        case .skipInbox, .markRead, .star, .moveToTrash, .markSpam, .dontNotify:
            return false
        }
    }

    /// The actions of the editor's action menu for an account, in order.
    ///
    /// - Parameter usesLabels: Whether the account has labels (Gmail).
    /// - Returns: Add label first for Gmail, Move to folder first otherwise;
    ///   Skip Inbox (archiving) and the rest are the same for every account.
    public static func actionKinds(usesLabels: Bool) -> [RuleActionKind] {
        let common: [RuleActionKind] = [.skipInbox, .markRead, .star, .moveToTrash, .markSpam, .dontNotify]
        return [usesLabels ? .addLabel : .moveTo] + common
    }

    /// The caption under "Apply to mail already in the Inbox".
    ///
    /// - Parameters:
    ///   - count: The conversations the rule would match.
    ///   - locale: The locale for the digit grouping.
    /// - Returns: "128 conversations", "1 conversation".
    public static func conversations(_ count: UInt32, locale: Locale = .current) -> String {
        count == 1 ? "1 conversation" : "\(ActivityFormat.count(UInt64(count), locale: locale)) conversations"
    }

    /// The undo toast after a rule was removed.
    ///
    /// - Parameter name: The rule's name.
    /// - Returns: "Removed <name>".
    public static func removed(_ name: String) -> String {
        "Removed \(name)"
    }
}

/// The one-line summary under a rule's name in Settings › Rules: its
/// conditions, " · ", its actions ("From github.com · Label GitHub, skip Inbox").
public enum RuleSummary {
    /// The summary of a rule.
    ///
    /// - Parameters:
    ///   - mode: Whether all conditions must match or any one.
    ///   - conditions: The conditions, in order.
    ///   - actions: The actions, in order.
    ///   - mailboxName: The name of a label or folder by mailbox id; `nil` for one that is gone.
    /// - Returns: The line.
    public static func text(
        mode: RuleMatchMode, conditions: [RuleConditionInfo], actions: [RuleActionInfo], mailboxName: (Int64) -> String?
    ) -> String {
        "\(self.conditions(conditions, mode: mode)) · \(self.actions(actions, mailboxName: mailboxName))"
    }

    /// The summary of a stored rule.
    ///
    /// - Parameters:
    ///   - rule: The rule.
    ///   - mailboxName: The name of a label or folder by mailbox id.
    /// - Returns: The line.
    public static func text(of rule: RuleInfo, mailboxName: (Int64) -> String?) -> String {
        text(mode: rule.mode, conditions: rule.conditions, actions: rule.actions, mailboxName: mailboxName)
    }

    /// The conditions' half. Each reads "<Field> <text>" for contains and
    /// is, "<Field> not <text>" for doesn't contain, "Has attachment" or "No
    /// attachment". They join with ", " when all must match and " or " when
    /// any one does; in the latter case neighbours on the same field with
    /// the same positive test share the field ("Subject receipt or invoice").
    ///
    /// - Parameters:
    ///   - conditions: The conditions, in order.
    ///   - mode: The match mode.
    /// - Returns: The text.
    public static func conditions(_ conditions: [RuleConditionInfo], mode: RuleMatchMode) -> String {
        switch mode {
        case .all:
            return conditions.map(condition).joined(separator: ", ")
        case .any:
            var parts: [String] = []
            var previous: RuleConditionInfo?
            for condition in conditions {
                if let previous, previous.field == condition.field, previous.test == condition.test,
                    isPositive(condition.test)
                {
                    parts.append(condition.text)
                } else {
                    parts.append(self.condition(condition))
                }
                previous = condition
            }
            return parts.joined(separator: " or ")
        }
    }

    /// One condition on its own.
    ///
    /// - Parameter condition: The condition.
    /// - Returns: Its text.
    static func condition(_ condition: RuleConditionInfo) -> String {
        let field: String = RuleText.title(of: condition.field)
        switch condition.test {
        case .contains, .is:
            return "\(field) \(condition.text)"
        case .doesNotContain:
            return "\(field) not \(condition.text)"
        case .yes:
            return "Has attachment"
        case .no:
            return "No attachment"
        }
    }

    /// Whether a test says the text is there (such neighbours can share their field).
    ///
    /// - Parameter test: The test.
    /// - Returns: `true` for contains and is.
    private static func isPositive(_ test: RuleTest) -> Bool {
        switch test {
        case .contains, .is:
            return true
        case .doesNotContain, .yes, .no:
            return false
        }
    }

    /// The actions' half: joined with ", ", the first one capitalised
    /// ("Label Finance, mark as read").
    ///
    /// - Parameters:
    ///   - actions: The actions, in order.
    ///   - mailboxName: The name of a label or folder by mailbox id.
    /// - Returns: The text.
    public static func actions(_ actions: [RuleActionInfo], mailboxName: (Int64) -> String?) -> String {
        let joined: String = actions.map { action($0, mailboxName: mailboxName) }.joined(separator: ", ")
        return joined.prefix(1).uppercased() + joined.dropFirst()
    }

    /// One action in lower case (names keep their capitals); a label or
    /// folder that is gone leaves just the verb.
    ///
    /// - Parameters:
    ///   - action: The action.
    ///   - mailboxName: The name of a label or folder by mailbox id.
    /// - Returns: Its text.
    static func action(_ action: RuleActionInfo, mailboxName: (Int64) -> String?) -> String {
        let name: String? = action.mailboxId.flatMap(mailboxName)
        switch action.kind {
        case .addLabel:
            return name.map { "label \($0)" } ?? "label"
        case .skipInbox:
            return "skip Inbox"
        case .moveTo:
            return name.map { "move to \($0)" } ?? "move"
        case .markRead:
            return "mark as read"
        case .star:
            return "star"
        case .moveToTrash:
            return "move to Trash"
        case .markSpam:
            return "mark as spam"
        case .dontNotify:
            return "don't notify"
        }
    }
}
