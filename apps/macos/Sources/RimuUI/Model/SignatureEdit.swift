import RimuCore

/// A change of some of an account's signature choices; what is `nil` stays as it is.
public struct SignatureEdit: Equatable, Sendable {
    /// Whether new mail gets the signature.
    public var onNew: Bool?
    /// Whether replies get it.
    public var onReplies: Bool?
    /// Whether forwards get it.
    public var onForwards: Bool?
    /// Where it goes in a reply or forward.
    public var position: SignaturePosition?

    /// Whether nothing is changed.
    var isEmpty: Bool {
        self == SignatureEdit()
    }

    /// Turn a kind's switch on or off.
    ///
    /// - Parameters:
    ///   - isOn: The new value.
    ///   - kind: The kind of mail.
    mutating func set(_ isOn: Bool, for kind: DraftKind) {
        switch kind {
        case .new:
            onNew = isOn
        case .reply:
            onReplies = isOn
        case .forward:
            onForwards = isOn
        }
    }

    /// Make the change.
    ///
    /// - Parameter choices: The choices to change.
    /// - Returns: The choices with it.
    func applied(to choices: SignatureChoices) -> SignatureChoices {
        SignatureChoices(
            onNew: onNew ?? choices.onNew, onReplies: onReplies ?? choices.onReplies,
            onForwards: onForwards ?? choices.onForwards, position: position ?? choices.position)
    }

    /// This change and a newer one, which wins where both change the same choice.
    ///
    /// - Parameter newer: The newer change.
    /// - Returns: Both in one.
    func followed(by newer: SignatureEdit) -> SignatureEdit {
        SignatureEdit(
            onNew: newer.onNew ?? onNew, onReplies: newer.onReplies ?? onReplies,
            onForwards: newer.onForwards ?? onForwards, position: newer.position ?? position)
    }

    /// This change without the choices another one changes too.
    ///
    /// - Parameter other: The other change.
    /// - Returns: What is left.
    func without(_ other: SignatureEdit) -> SignatureEdit {
        SignatureEdit(
            onNew: other.onNew == nil ? onNew : nil, onReplies: other.onReplies == nil ? onReplies : nil,
            onForwards: other.onForwards == nil ? onForwards : nil, position: other.position == nil ? position : nil)
    }

    /// What this change and another one set to the same value.
    ///
    /// - Parameter other: The other change.
    /// - Returns: The common part.
    func common(with other: SignatureEdit) -> SignatureEdit {
        SignatureEdit(
            onNew: onNew == other.onNew ? onNew : nil, onReplies: onReplies == other.onReplies ? onReplies : nil,
            onForwards: onForwards == other.onForwards ? onForwards : nil, position: position == other.position ? position : nil)
    }
}
