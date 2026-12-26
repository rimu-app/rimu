import CoreGraphics
import Foundation

/// A step of a rule in its account's running order: the items of the
/// right-click menu in Settings › Rules (Figma "57 · Reorder rules" 692:98850).
public enum RuleMove: CaseIterable, Equatable, Sendable {
    /// One place earlier.
    case up
    /// One place later.
    case down

    /// The menu item's text.
    public var title: String {
        switch self {
        case .up: return "Move Up"
        case .down: return "Move Down"
        }
    }

    /// How the rule's place changes.
    var step: Int {
        switch self {
        case .up: return -1
        case .down: return 1
        }
    }
}

/// A rule being dragged in the list. It stays among its account's rules.
public struct RuleDrag: Equatable, Sendable {
    /// The rule.
    public let ruleID: Int64
    /// Its account.
    public let accountID: Int64
    /// Its place among its account's rules when the drag began (0 is the first).
    public let start: Int
    /// How many rules its account has.
    public let count: Int
    /// How far its row is from where it began, kept within its account's rows.
    public private(set) var offset: CGFloat = 0
    /// The place it takes when dropped now.
    public private(set) var place: Int

    /// Begin a drag.
    ///
    /// - Parameters:
    ///   - ruleID: The rule.
    ///   - accountID: Its account.
    ///   - start: Its place among its account's rules.
    ///   - count: How many rules its account has.
    init(ruleID: Int64, accountID: Int64, start: Int, count: Int) {
        self.ruleID = ruleID
        self.accountID = accountID
        self.start = start
        self.count = count
        self.place = start
    }

    /// Follow the pointer.
    ///
    /// - Parameters:
    ///   - distance: How far the pointer is from where the drag began, down is positive.
    ///   - rowHeight: The height of a row.
    mutating func move(by distance: CGFloat, rowHeight: CGFloat) {
        let highest: CGFloat = -CGFloat(start) * rowHeight
        let lowest: CGFloat = CGFloat(count - 1 - start) * rowHeight
        offset = min(max(distance, highest), lowest)
        place = start + Int((offset / rowHeight).rounded())
    }

    /// How many rows a rule's row moves to make room.
    ///
    /// - Parameter index: The rule's place among the account's rules; the
    ///   dragged rule's own row, drawn as the gap, goes to where it will land.
    /// - Returns: Rows down (negative is up).
    func shift(ofRowAt index: Int) -> Int {
        if index == start {
            return place - start
        }
        if start < index && index <= place {
            return -1
        }
        if place <= index && index < start {
            return 1
        }
        return 0
    }
}

/// The open right-click menu of a rule's row.
public struct RuleMenuState: Equatable, Sendable {
    /// The rule.
    public let ruleID: Int64
    /// Where the click was, in the window's coordinates (top-left origin).
    public let point: CGPoint
    /// The highlighted item (the pointer's, or the arrow keys'), if any.
    public var highlighted: RuleMove?
}

/// The order of an account's rules, as lists of their ids. Pure.
enum RuleOrder {
    /// Put a rule at another place.
    ///
    /// - Parameters:
    ///   - ruleID: The rule.
    ///   - place: Its new place, 0 first; one outside the list means its nearest end.
    ///   - order: The rules in running order.
    /// - Returns: The new order; `nil` when the rule is not there or stays where it is.
    static func moving(_ ruleID: Int64, to place: Int, in order: [Int64]) -> [Int64]? {
        guard let current = order.firstIndex(of: ruleID) else {
            return nil
        }
        let target: Int = min(max(place, 0), order.count - 1)
        guard target != current else {
            return nil
        }
        var moved: [Int64] = order
        moved.remove(at: current)
        moved.insert(ruleID, at: target)
        return moved
    }

    /// Put a removed rule back after the nearest rule that ran before it
    /// and is still there; the others keep the order they have now.
    ///
    /// - Parameters:
    ///   - restored: The rule's new id.
    ///   - removed: The id it had.
    ///   - before: The order when it was removed, itself included.
    ///   - current: The order now; the restored rule may be in it.
    /// - Returns: The order with the restored rule at its place.
    static func restoring(_ restored: Int64, removed: Int64, before: [Int64], current: [Int64]) -> [Int64] {
        var order: [Int64] = current.filter { $0 != restored }
        let previous: Int? = before.prefix { $0 != removed }.reversed().lazy.compactMap { order.firstIndex(of: $0) }.first
        order.insert(restored, at: previous.map { $0 + 1 } ?? 0)
        return order
    }
}
