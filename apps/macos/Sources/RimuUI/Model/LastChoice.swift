/// What the user chose last in the main window's list, to tell later whether
/// they chose something else since. It is noted when something is asked for,
/// not once that begins: a click before then counts too.
struct LastChoice: Equatable {
    /// `ReaderModel.choices` of the mailbox tab then.
    let openings: Int
    /// The rows selected then.
    let selection: ListSelection
}

extension AppModel {
    /// What was chosen last, now.
    var lastChoice: LastChoice {
        LastChoice(openings: reader.choices, selection: list.multi)
    }
}
