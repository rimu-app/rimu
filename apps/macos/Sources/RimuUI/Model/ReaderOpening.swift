/// The mailbox a conversation counts as opened from when a reader shows it
/// (`ReaderModel.openedFrom`), which decides whether it shows mail in Trash
/// or Junk.
public enum ReaderOpening: Equatable, Sendable {
    /// Its row's: the conversation is opened.
    case ofRow
    /// The one it was opened from before: what is open is only loaded again.
    case asBefore
    /// The one it was opened from before while the message it is opened on
    /// is shown from there, else its row's: a search hit is opened in a
    /// reader that has its conversation already.
    case asBeforeIfShown
}
