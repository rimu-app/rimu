import RimuCore

/// What the core says about the files that came into a quick reply with an
/// original, asked before its mode or message changes
/// (`QuickReplyModel.recognizeOriginalFiles`).
struct OriginalFiles {
    /// The files that come with what is answered now, or why they cannot be
    /// read; `nil` when they were known.
    let known: Result<[DraftFile], Error>?
    /// The files of the original that a removal left some of; `nil` when
    /// none were left or it cannot be read.
    let left: [DraftFile]?
    /// The message `left` is known to be from (`ComposeModel.filesLeftOf`);
    /// `nil` when it is only the one answered now.
    let leftOf: UInt64?
}
