import RimuCore

/// A conversation a reader began to show and has yet to load (`ReaderModel.beginShow`).
struct ReaderLoad {
    /// Which of the reader's loads it is; only the newest one goes on.
    let number: Int
    /// The list row it was opened from.
    let row: MessageRow
    /// Whether the row's conversation is shown, else the one message.
    let conversation: Bool
    /// A message of the conversation to expand; `nil` for the default choice.
    let target: UInt64?
}

/// A message a reader expanded whose text may still have to be rendered (`ReaderModel.finishFocus`).
struct FocusMove {
    /// The message.
    let id: UInt64
    /// Whether it was expanded before.
    let wasExpanded: Bool
}
