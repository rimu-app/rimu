import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The wording of mail rules: the editor's menus, a rule's summary line
/// (Figma 366:44072) and its Activity lines (Figma 370:45428).
final class RuleTextTests: XCTestCase {
    /// A condition.
    private func condition(_ field: RuleField, _ test: RuleTest, _ text: String = "") -> RuleConditionInfo {
        RuleConditionInfo(field: field, test: test, text: text)
    }

    /// An action.
    private func action(_ kind: RuleActionKind, _ mailbox: Int64? = nil) -> RuleActionInfo {
        RuleActionInfo(kind: kind, mailboxId: mailbox)
    }

    /// The names of the sample labels and folders.
    private let names: [Int64: String] = [1: "GitHub", 2: "Finance", 3: "Newsletters"]

    /// A summary with the sample names.
    private func summary(_ mode: RuleMatchMode, _ conditions: [RuleConditionInfo], _ actions: [RuleActionInfo]) -> String {
        RuleSummary.text(mode: mode, conditions: conditions, actions: actions) { self.names[$0] }
    }

    /// The four rows of the Figma frame.
    func testSummariesOfTheDesign() {
        XCTAssertEqual(
            summary(.all, [condition(.from, .contains, "github.com")], [action(.addLabel, 1), action(.skipInbox)]),
            "From github.com · Label GitHub, skip Inbox")
        XCTAssertEqual(
            summary(
                .any, [condition(.subject, .contains, "receipt"), condition(.subject, .contains, "invoice")],
                [action(.addLabel, 2), action(.markRead)]),
            "Subject receipt or invoice · Label Finance, mark as read")
        XCTAssertEqual(
            summary(
                .any, [condition(.subject, .contains, "Accepted:"), condition(.subject, .contains, "Declined:")],
                [action(.moveToTrash)]),
            "Subject Accepted: or Declined: · Move to Trash")
        XCTAssertEqual(
            summary(.all, [condition(.from, .contains, "substack.com")], [action(.moveTo, 3)]),
            "From substack.com · Move to Newsletters")
    }

    /// Every test and how conditions join: ", " for all, " or " for any,
    /// sharing the field only between neighbours with the same positive test.
    func testConditionWording() {
        XCTAssertEqual(RuleSummary.conditions([condition(.toOrCc, .is, "me@example.com")], mode: .all), "To or Cc me@example.com")
        XCTAssertEqual(RuleSummary.conditions([condition(.body, .doesNotContain, "unsubscribe")], mode: .all), "Body not unsubscribe")
        XCTAssertEqual(RuleSummary.conditions([condition(.hasAttachment, .yes)], mode: .all), "Has attachment")
        XCTAssertEqual(RuleSummary.conditions([condition(.hasAttachment, .no)], mode: .all), "No attachment")
        XCTAssertEqual(
            RuleSummary.conditions([condition(.attachmentName, .contains, ".pdf")], mode: .any), "Attachment name .pdf")
        let pair: [RuleConditionInfo] = [condition(.subject, .contains, "receipt"), condition(.subject, .contains, "invoice")]
        XCTAssertEqual(RuleSummary.conditions(pair, mode: .all), "Subject receipt, Subject invoice")
        XCTAssertEqual(
            RuleSummary.conditions(pair + [condition(.hasAttachment, .yes)], mode: .any),
            "Subject receipt or invoice or Has attachment")
        XCTAssertEqual(
            RuleSummary.conditions(
                [condition(.subject, .contains, "a"), condition(.from, .contains, "b"), condition(.subject, .contains, "c")],
                mode: .any),
            "Subject a or From b or Subject c", "only neighbours share a field")
        XCTAssertEqual(
            RuleSummary.conditions(
                [condition(.subject, .doesNotContain, "a"), condition(.subject, .doesNotContain, "b")], mode: .any),
            "Subject not a or Subject not b", "negative tests keep their field")
        XCTAssertEqual(
            RuleSummary.conditions([condition(.from, .contains, "a"), condition(.from, .is, "b")], mode: .any),
            "From a or From b", "different tests keep their field")
    }

    /// Every action, the first capitalised and the rest lower-case; a label
    /// or folder that is gone leaves the verb.
    func testActionWording() {
        let all: [RuleActionInfo] = [
            action(.star), action(.addLabel, 1), action(.skipInbox), action(.moveTo, 3), action(.markRead),
            action(.moveToTrash), action(.markSpam), action(.dontNotify),
        ]
        XCTAssertEqual(
            RuleSummary.actions(all) { self.names[$0] },
            "Star, label GitHub, skip Inbox, move to Newsletters, mark as read, move to Trash, mark as spam, don't notify")
        for (kind, text): (RuleActionKind, String) in [
            (.skipInbox, "Skip Inbox"), (.markRead, "Mark as read"), (.markSpam, "Mark as spam"), (.dontNotify, "Don't notify"),
        ] {
            XCTAssertEqual(RuleSummary.actions([action(kind)]) { _ in nil }, text)
        }
        XCTAssertEqual(RuleSummary.actions([action(.addLabel, 9), action(.moveTo, nil)]) { self.names[$0] }, "Label, move")
    }

    /// The menus: fields, tests per field (as the core lists them), modes,
    /// and the actions of a Gmail and of another account.
    func testMenus() {
        XCTAssertEqual(
            RuleText.fields.map(RuleText.title(of:)),
            ["From", "To or Cc", "Subject", "Body", "Attachment name", "Has attachment"])
        XCTAssertEqual(RuleText.tests(for: .from).map(RuleText.title(of:)), ["contains", "doesn't contain", "is"])
        XCTAssertEqual(RuleText.tests(for: .subject).map(RuleText.title(of:)), ["contains", "doesn't contain"])
        XCTAssertEqual(RuleText.tests(for: .hasAttachment).map(RuleText.title(of:)), ["yes", "no"])
        for field in RuleText.fields {
            XCTAssertEqual(RuleText.tests(for: field), ruleFieldTests(field: field), "\(field)")
            for test in RuleText.tests(for: field) {
                XCTAssertEqual(RuleText.takesText(test), field != .hasAttachment)
            }
        }
        XCTAssertEqual(RuleText.modes.map(RuleText.title(of:)), ["All match", "Any matches"])
        XCTAssertEqual(
            RuleText.actionKinds(usesLabels: true).map(RuleText.title(of:)),
            ["Add label", "Skip Inbox", "Mark as read", "Star", "Move to Trash", "Mark as spam", "Don't notify"])
        XCTAssertEqual(
            RuleText.actionKinds(usesLabels: false).map(RuleText.title(of:)),
            ["Move to folder", "Skip Inbox", "Mark as read", "Star", "Move to Trash", "Mark as spam", "Don't notify"])
        XCTAssertEqual(
            (RuleText.actionKinds(usesLabels: true) + [.moveTo]).filter(RuleText.takesMailbox), [.addLabel, .moveTo])
    }

    /// The count caption and the undo toast.
    func testCaptions() {
        let locale: Locale = Locale(identifier: "en_US")
        XCTAssertEqual(RuleText.conversations(128, locale: locale), "128 conversations")
        XCTAssertEqual(RuleText.conversations(1, locale: locale), "1 conversation")
        XCTAssertEqual(RuleText.conversations(0, locale: locale), "0 conversations")
        XCTAssertEqual(RuleText.conversations(1204, locale: locale), "1,204 conversations")
        XCTAssertEqual(RuleText.removed("Receipts"), "Removed Receipts")
    }

    /// A run's Activity lines: a done line per rule that changed mail, an
    /// error line per skipped rule, nothing for a rule that only matched.
    func testActivityLines() {
        let now: Date = Date(timeIntervalSince1970: 1_700_000_000)
        let runs: [RuleRun] = [
            RuleRun(ruleId: 1, name: "GitHub", matched: 3, acted: 3, skipped: nil),
            RuleRun(ruleId: 2, name: "Receipts", matched: 2, acted: 0, skipped: .labelMissing(name: "Finance")),
            RuleRun(ruleId: 3, name: "Quiet", matched: 4, acted: 0, skipped: nil),
            RuleRun(ruleId: 4, name: "One", matched: 1, acted: 1, skipped: nil),
        ]
        let entries: [ActivityEntry] = ActivityEvents.ruleRuns(
            runs, accountID: 7, accountName: "Work", now: now, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(entries.map(\.text), ["Ran rule GitHub", "Couldn't run rule Receipts", "Ran rule One"])
        XCTAssertEqual(entries.map(\.result), ["3 messages", "Label Finance not found", "1 message"])
        XCTAssertEqual(entries.map(\.status), [.done, .error, .done])
        XCTAssertTrue(entries.allSatisfy { $0.accountID == 7 && $0.accountName == "Work" && $0.time == now && $0.detail == nil })

        XCTAssertEqual(ActivityEvents.missingText(.folderMissing(name: "Receipts")), "Folder Receipts not found")
        XCTAssertEqual(ActivityEvents.missingText(.folderMissing(name: nil)), "Folder not found")
        XCTAssertEqual(ActivityEvents.missingText(.labelMissing(name: nil)), "Label not found")

        let failed: ActivityEntry = ActivityEvents.ruleRunFailed(
            name: "GitHub", message: "disk full", accountID: 7, accountName: "Work", now: now)
        XCTAssertEqual(failed.text, "Couldn't run rule GitHub")
        XCTAssertEqual(failed.detail, ActivityErrorDetail(message: "disk full", fixable: false))
    }
}
