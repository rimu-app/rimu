import Foundation
import Observation
import RimuCore

/// One quick reply under a conversation (Figma "Quick reply"): the
/// `ComposeModel` that saves, sends and undoes it exactly as a compose
/// window would, plus what the box adds: the mode, the message answered,
/// the user's part of the text (`QuickReplyText`) and whether the box is open.
@MainActor
@Observable
public final class QuickReplyModel {
    /// The draft behind the box (recipients, From, attachments, saving, sending).
    public let compose: ComposeModel
    /// The conversation the reply belongs to; another one once that became
    /// part of it (`ReaderModel.refresh`).
    public internal(set) var threadID: Int64
    /// How it answers.
    public private(set) var mode: QuickReplyMode
    /// The message answered.
    public private(set) var targetID: UInt64
    /// The conversation's newest message; `nil` while it is not known (the
    /// conversation is loading, or could not be read). The reader that
    /// shows the box keeps it (`ReaderModel.tellNewest`).
    public internal(set) var newestID: UInt64?
    /// The conversation's messages as its reader knows them; `nil` while
    /// that loads or could not be read.
    @ObservationIgnored var conversationIDs: Set<UInt64>?
    /// What the user typed in the box (the text above the tail).
    public private(set) var userText: String
    /// The core's reply or forward Markdown for the target and mode.
    public private(set) var original: String
    /// Whether the box is open (Focused) rather than the idle row.
    public private(set) var isOpen: Bool
    /// How often the box was closed or left its reader: an action of an earlier opening does nothing (`QuickReplyPress`).
    @ObservationIgnored private(set) var closings: Int = 0
    /// Whether the draft ends with the generated tail (false for a restored
    /// draft whose quote was edited in the full editor: the box then edits it all).
    public private(set) var hasTail: Bool
    /// Bumped whenever the body should take the keyboard.
    public private(set) var focusRequests: Int = 0
    /// The field whose address input is open in the recipients row (the
    /// "+" or the "Cc" link turned into an input); `nil` shows them.
    public private(set) var addressInput: AddressField?
    /// Bumped whenever the address input should take the keyboard.
    public private(set) var addressFocusRequests: Int = 0
    /// Bumped whenever the body should take the keyboard without the box
    /// being reopened (Tab out of the address input); the caret stays.
    public private(set) var bodyFocusRequests: Int = 0
    /// The mode menu, while it is open.
    public private(set) var modeMenu: QuickReplyModeMenu?
    /// Bumped whenever the address input should take the keyboard (a send
    /// refused for having no recipient).
    public private(set) var recipientFocusRequests: Int = 0
    /// A change of mode or message that was asked for and is being read.
    struct PendingRetarget {
        /// Tells this request from the ones before and after it.
        let id: UUID
        /// The mode asked for.
        let mode: QuickReplyMode
        /// The message to answer.
        let targetID: UInt64
        /// Whether the conversation must still show that message when the
        /// change is applied ("Reply to the latest instead").
        let needsShown: Bool
    }

    /// The latest change asked for that is not applied yet. Only this one
    /// is applied; while it is read the box is not sent, as it does not
    /// show the recipients asked for.
    @ObservationIgnored private(set) var pendingRetarget: PendingRetarget?
    /// Attachments that came with the core's draft (a forward's originals),
    /// replaced when the mode or target changes; the user's own stay.
    @ObservationIgnored private var coreAttachmentIDs: Set<UUID>
    /// Whether it could not be told which files of a restored draft came
    /// with its original, as the core did not give that; it is asked again
    /// before the mode or message changes.
    @ObservationIgnored private(set) var hasUnknownFiles: Bool
    /// Whether it is known since which files a removal left of an original (`ComposeDraft.mayHoldOriginal`).
    @ObservationIgnored private var knowsFilesLeft: Bool = false
    /// The answer the user was last asked to check files of unknown origin for.
    @ObservationIgnored private var askedToCheckFor: (mode: QuickReplyMode, targetID: UInt64)?

    /// Create a quick reply over a compose model whose Markdown is
    /// `userText` followed by the tail for `original`.
    ///
    /// - Parameters:
    ///   - compose: The draft.
    ///   - threadID: The conversation.
    ///   - mode: How it answers.
    ///   - targetID: The message answered.
    ///   - newestID: The conversation's newest message, once known.
    ///   - original: The core's Markdown for the target and mode.
    ///   - userText: What the box shows.
    ///   - isOpen: Whether the box starts open.
    ///   - hasTail: Whether the draft ends with the generated tail.
    ///   - coreAttachmentIDs: The attachments that came with the core's
    ///     draft; `nil` when all of them did (a new box).
    ///   - hasUnknownFiles: Whether some may have come with it that are not among those.
    public init(
        compose: ComposeModel, threadID: Int64, mode: QuickReplyMode, targetID: UInt64, newestID: UInt64?,
        original: String, userText: String, isOpen: Bool, hasTail: Bool = true, coreAttachmentIDs: Set<UUID>? = nil,
        hasUnknownFiles: Bool = false
    ) {
        self.hasTail = hasTail
        self.compose = compose
        self.threadID = threadID
        self.mode = mode
        self.targetID = targetID
        self.newestID = newestID
        self.original = original
        self.userText = userText
        self.isOpen = isOpen
        self.hasUnknownFiles = hasUnknownFiles
        self.coreAttachmentIDs = coreAttachmentIDs ?? Set(compose.draft.attachments.map(\.id))
        compose.forwardOf = Self.forwardOf(mode: mode, target: targetID)
        if isOpen {
            focusRequests = 1
        }
        // The missing attachment check reads only what the user typed in the
        // box; once the draft moves to a compose window it reads all of it.
        compose.attachmentWarning.ownText = { [weak self] in self?.userText }
        // The box holds the typed text: a field left in it is not rewritten behind it.
        compose.templates.fillsLater = false
    }

    /// A core draft with its recipients finished, so the box shows them all
    /// as chips (the compose window leaves the last one in its input).
    ///
    /// - Parameter draft: The draft.
    /// - Returns: The draft with ", " after non-empty To and Cc.
    public static func committingRecipients(_ draft: ComposeDraft) -> ComposeDraft {
        var draft: ComposeDraft = draft
        draft.to = committed(draft.to)
        draft.cc = committed(draft.cc)
        return draft
    }

    /// An address list with its last entry finished.
    ///
    /// - Parameter text: The field text.
    /// - Returns: The text followed by ", " unless it is empty or already finished.
    private static func committed(_ text: String) -> String {
        RecipientTokens.trailing(text).isEmpty ? text : text + ", "
    }

    /// The generated text after the user's part, with the current account's
    /// signature while "Add signature" is ticked.
    public var tail: String {
        tail(adding: compose.addsSignature)
    }

    /// The generated text after the user's part for a signature choice.
    ///
    /// - Parameter adds: Whether the message gets the signature.
    /// - Returns: The tail; empty when the box edits the whole text.
    private func tail(adding adds: Bool) -> String {
        guard hasTail else {
            return ""
        }
        return QuickReplyText.tail(
            original: original,
            signature: compose.account?.draftSignature(
                for: mode.kind.layout(originalApart: compose.draft.quoted != nil), adds: adds) ?? .none)
    }

    /// Whether the box answers a message other than the newest, as far as
    /// that is known (the context row shows).
    public var isEarlier: Bool {
        newestID.map { $0 != targetID } ?? false
    }

    /// Whether the "Add signature" checkbox shows: the sending account has a
    /// signature, even when it does not sign this kind of mail by itself.
    public var showsSignatureCheckbox: Bool {
        compose.showsSignatureCheckbox
    }

    /// Whether the reply or forward is sent with the signature.
    public var addsSignature: Bool {
        compose.addsSignature
    }

    /// Tick or untick "Add signature": the tail is written again with or
    /// without the signature, so the message is sent as the box says. A
    /// box that edits the whole text (no tail) changes it as a compose
    /// window does (`ComposeModel.setAddsSignature`).
    ///
    /// - Parameter adds: Whether the message gets the signature.
    public func setAddsSignature(_ adds: Bool) {
        guard adds != compose.addsSignature else {
            return
        }
        guard hasTail else {
            compose.setAddsSignature(adds)
            userText = compose.draft.markdown
            return
        }
        var draft: ComposeDraft = compose.draft
        draft.addsSignature = adds
        draft.markdown = QuickReplyText.join(user: userText, tail: tail(adding: adds))
        compose.draft = draft
    }

    /// Whether the reply is still being written (not sending, sent or discarded).
    public var isEditing: Bool {
        switch compose.phase {
        case .editing:
            return !compose.isDiscarded
        case .sending, .sent:
            return false
        }
    }

    /// Whether the closed box holds a draft worth showing in the idle field:
    /// it was saved or something was changed.
    public var hasDraft: Bool {
        compose.savedDraftID != nil || !compose.isUntouched
    }

    /// Whether this is a closed box holding nothing of the user's: the
    /// idle field then shows a saved reply of the conversation instead,
    /// if there is one, and opens that.
    var isBlank: Bool {
        isEditing && !isOpen && !hasDraft && pendingRetarget == nil
    }

    /// The first line of the user's text, for the idle row of a closed box.
    public var firstLine: String? {
        isEditing ? QuickReplyText.firstLine(of: userText) : nil
    }

    /// Change the user's text; the draft gets it followed by the tail.
    ///
    /// - Parameter text: The box's text.
    public func setUserText(_ text: String) {
        guard compose.acceptsEdits else {
            return
        }
        userText = text
        rejoin()
    }

    /// The box as it is now, for an action whose task runs later.
    public var press: QuickReplyPress {
        QuickReplyPress(self)
    }

    /// The attachments of a restored draft that came with the original:
    /// for each file of the core's draft the first saved one with its
    /// name, type and bytes. The saved draft does not tell them apart;
    /// every other file is the user's own. (The content id and "Reduce
    /// file size" are not compared: saving and the user change them.)
    ///
    /// - Parameters:
    ///   - saved: The restored draft's attachments.
    ///   - fresh: The files the core's draft for its mode and message comes with.
    /// - Returns: The ids of those among `saved`.
    static func originalAttachments(among saved: [ComposeAttachment], from fresh: [DraftFile]) -> Set<UUID> {
        var found: Set<UUID> = []
        for file in fresh {
            let match: ComposeAttachment? = saved.first {
                !found.contains($0.id) && $0.filename == file.filename && $0.mime == file.mime && $0.data == file.data
            }
            if let match {
                found.insert(match.id)
            }
        }
        return found
    }

    /// Tell which files of the draft came with an original, once the core
    /// gives that. Files that a removal left are all known only when it is
    /// known which message they are from: the one answered now can be another.
    ///
    /// - Parameter files: What the core gave.
    func recognizeOriginalFiles(_ files: OriginalFiles) {
        if hasUnknownFiles, case .success(let known) = files.known {
            coreAttachmentIDs.formUnion(Self.originalAttachments(among: compose.draft.attachments, from: known))
            hasUnknownFiles = false
        }
        knowsFilesLeft = false
        if compose.draft.mayHoldOriginal, let left = files.left {
            coreAttachmentIDs.formUnion(Self.originalAttachments(among: compose.draft.attachments, from: left))
            knowsFilesLeft = files.leftOf != nil && files.leftOf == compose.filesLeftOf
        }
    }

    /// The user's own files, as far as is known: those that stay in another answer.
    private var ownFiles: [ComposeAttachment] {
        let gone: Set<UUID> = coreAttachmentIDs.union(compose.includedOriginal?.files ?? [])
        return compose.draft.attachments.filter { !gone.contains($0.id) }
    }

    /// Whether the draft carries an encrypted original whose files are not known.
    var carriesUnknownFiles: Bool {
        hasUnknownFiles && compose.includedOriginal == nil && compose.sendsEncryptedOriginal
    }

    /// Whether files that would stay in another answer may have come with
    /// an encrypted original: the one the draft carries, or one that was
    /// taken out without them.
    private var mayKeepOriginalFiles: Bool {
        (carriesUnknownFiles || (compose.draft.mayHoldOriginal && !knowsFilesLeft)) && !ownFiles.isEmpty
    }

    /// Whether switching the answer could send files of an encrypted
    /// original unencrypted with one they were not chosen for. The box stays
    /// as it is while the original is in it. Once "Remove" took that out, the
    /// files go along if the user approves them (`approvesFiles`).
    var exposesOriginalFilesElsewhere: Bool {
        mayKeepOriginalFiles && !compose.draft.encrypts
    }

    /// Whether the user approved that files of unknown origin go to another
    /// answer: the first time it is asked for, a note asks to check them, and
    /// asking for the same answer again is the approval, for that one only.
    ///
    /// - Parameters:
    ///   - mode: The mode asked for.
    ///   - targetID: The message to answer.
    /// - Returns: `false` the first time.
    func approvesFiles(in mode: QuickReplyMode, to targetID: UInt64) -> Bool {
        if let asked = askedToCheckFor, asked == (mode, targetID) {
            return true
        }
        askedToCheckFor = (mode, targetID)
        compose.additionFailed(EncryptedOriginalText.checkRest)
        return false
    }

    /// Open the box and give the body the keyboard.
    public func open() {
        isOpen = true
        focusRequests += 1
    }

    /// Whether the box starts in its address input: a forward to nobody yet.
    /// Otherwise its text has the keyboard when it opens.
    var takesRecipientFirst: Bool {
        mode == .forward && compose.chips(in: .to).isEmpty
    }

    /// Give the text of the open box the keyboard, where the cursor is.
    public func requestBodyFocus() {
        bodyFocusRequests += 1
    }

    /// Open the mode menu on the current mode, or close it when it is open.
    public func toggleModeMenu() {
        modeMenu = modeMenu == nil ? QuickReplyModeMenu(current: mode) : nil
    }

    /// Close the mode menu without choosing (Esc, a click outside).
    public func closeModeMenu() {
        modeMenu = nil
    }

    /// Move the mode menu's highlight (Up -1, Down +1).
    ///
    /// - Parameter delta: Rows to move.
    public func moveModeHighlight(by delta: Int) {
        modeMenu?.move(by: delta)
    }

    /// Highlight the mode menu row under the pointer.
    ///
    /// - Parameter mode: The row's mode.
    public func highlightMode(_ mode: QuickReplyMode) {
        modeMenu?.highlight(mode)
    }

    /// Whether the recipients row shows a field's label and chips: To
    /// always; Cc and Bcc while they have recipients or their input is open,
    /// and while recipients are dragged.
    ///
    /// - Parameter field: The field.
    /// - Returns: `true` when the field is shown.
    public func showsRecipients(_ field: AddressField) -> Bool {
        switch field {
        case .to:
            return true
        case .cc, .bcc:
            return !compose.chips(in: field).isEmpty || addressInput == field || compose.recipientDrag != nil
        }
    }

    /// Give the address input the keyboard (after a send without recipients).
    public func requestRecipientFocus() {
        recipientFocusRequests += 1
        openAddressInput(.to)
    }

    /// Open a field's address input with the keyboard (the "+", the "Cc"
    /// link, a forward's empty To); another field's input closes.
    ///
    /// - Parameter field: The field.
    public func openAddressInput(_ field: AddressField) {
        if let open = addressInput, open != field {
            compose.finishTyping(in: open)
        }
        if compose.selectedRecipients(in: field).isEmpty {
            compose.clearRecipientSelection()
        }
        addressInput = field
        addressFocusRequests += 1
    }

    /// Close the address input (Tab, Esc, a click away): a valid typed address
    /// becomes a chip, the rest is dropped, and the "+" shows again.
    public func closeAddressInput() {
        guard let field = addressInput else {
            return
        }
        compose.finishTyping(in: field)
        compose.clearRecipientSelection()
        addressInput = nil
    }

    /// Begin to drag a recipient (`ComposeModel.beginRecipientDrag`). The
    /// address input closes: what was typed in full becomes a recipient,
    /// after the others, so the selected ones stay the same.
    ///
    /// - Parameters:
    ///   - index: Its position.
    ///   - field: Its field.
    ///   - grab: How far the pointer is from its top left corner.
    ///   - point: The pointer in the window, from the top left.
    /// - Returns: `false` when it cannot go anywhere.
    @discardableResult
    func beginRecipientDrag(at index: Int, in field: AddressField, grab: CGSize, point: CGPoint) -> Bool {
        let selected: Set<Int> = compose.selectedRecipients(in: field)
        closeAddressInput()
        if !selected.isEmpty {
            compose.recipientSelection = RecipientSelection(
                field: field, entries: compose.chips(in: field).map(\.entry), indexes: selected)
        }
        return compose.beginRecipientDrag(at: index, in: field, grab: grab, point: point)
    }

    /// A key while the address input has the keyboard: Return turns the
    /// selected suggestion or a valid address into a chip (otherwise nothing
    /// happens) and the input stays; Tab does the same, then closes the
    /// input and moves the keyboard to the body (where Return is a new
    /// line); Backspace in an empty input removes the last chip; the recipient
    /// keys go to `ComposeModel.handleRecipientKey`; Esc ends their
    /// selection, else closes the suggestions when they show, otherwise the
    /// input, and then goes on to close the box; Up and Down move in the suggestions.
    ///
    /// - Parameter key: The key.
    /// - Returns: `true` when the input used it; `false` when no input is open
    ///   or the key goes on to the field or the box.
    public func handleAddressKey(_ key: QuickReplyKey) -> Bool {
        guard let field = addressInput else {
            return false
        }
        switch key {
        case .compose(.accept):
            compose.commitTyping(in: field)
            return true
        case .compose(.tab):
            compose.commitTyping(in: field)
            closeAddressInput()
            bodyFocusRequests += 1
            return true
        case .compose(.escape):
            if compose.escapeRecipients() {
                return true
            }
            if compose.suggester.isShowing {
                compose.suggester.dismiss()
                return true
            }
            // The input closes and Esc goes on to close the box.
            closeAddressInput()
            return false
        case .recipient(let press):
            switch compose.handleRecipientKey(press, typingIn: field) {
            case .ignored:
                return false
            case .handled:
                return true
            case .moved(let target):
                openAddressInput(target)
                return true
            }
        case .deleteBackward:
            return compose.removeLastChip(in: field)
        case .compose(.up), .compose(.down), .compose(.send), .compose(.toggleZen), .compose(.togglePreview),
            .compose(.toggleEncryption), .fullEditor:
            return false
        }
    }

    /// Close the box to the idle row (the text stays; the caller saves it).
    public func close() {
        isOpen = false
        closings += 1
        // What was asked about the files is asked again when it is opened.
        askedToCheckFor = nil
        compose.wasAskedToCheck = false
        // What closes is what the box shows: a change still being read is dropped.
        cancelRetarget()
    }

    /// The box left its reader (for a compose window, or with its
    /// conversation): nothing asked of it there is carried out any more.
    func leftReader() {
        closings += 1
        askedToCheckFor = nil
        cancelRetarget()
    }

    /// Ask for another mode or message; it replaces a change asked for before.
    ///
    /// - Parameters:
    ///   - mode: The mode.
    ///   - targetID: The message to answer.
    ///   - needsShown: Whether the conversation must still show it when the change is applied.
    /// - Returns: The request, for `endRetarget(_:)`.
    func beginRetarget(mode: QuickReplyMode, targetID: UInt64, needsShown: Bool) -> UUID {
        let request: PendingRetarget = PendingRetarget(
            id: UUID(), mode: mode, targetID: targetID, needsShown: needsShown)
        pendingRetarget = request
        return request.id
    }

    /// The core answered a request.
    ///
    /// - Parameter id: The request.
    /// - Returns: `true` when it is still the latest one, which is then
    ///   over; `false` when it was replaced or dropped.
    func endRetarget(_ id: UUID) -> Bool {
        guard pendingRetarget?.id == id else {
            return false
        }
        pendingRetarget = nil
        return true
    }

    /// The message answered, when the conversation is known not to have it any more.
    var goneTargetID: UInt64? {
        conversationIDs.map { $0.contains(targetID) } == false ? targetID : nil
    }

    /// Drop the change being read, if any: the box stays as it is shown.
    func cancelRetarget() {
        pendingRetarget = nil
    }

    /// Send from another address (the From menu); another account's
    /// signature replaces the old one in the tail, and "Add signature"
    /// starts over with that account's choice for this kind of mail.
    ///
    /// - Parameters:
    ///   - accountID: The address's account.
    ///   - email: The address.
    public func chooseFrom(accountID: Int64, email: String) {
        compose.chooseFrom(accountID: accountID, email: email)
        rejoin()
    }

    /// Answer in another mode or another message: recipients, subject and
    /// the original come from the core's new draft (a forward's quoted HTML
    /// original and its inline images with it; a reply has none, so
    /// switching from Forward drops them); the user's text, the sending
    /// address and the user's own attachments stay. "Add signature" stays
    /// as it is between Reply and Reply all and from message to message;
    /// between a reply and a forward it starts over with the account's
    /// choice for the new kind of mail. An encrypted original the user put
    /// in is left out again, with its files. When it is not known which
    /// those are, all stay, and the lock then opens only after the user
    /// checked them; with an open lock the caller switches only if the user
    /// approved them (`exposesOriginalFilesElsewhere`). A closed lock stays closed: an
    /// answer that was to be encrypted never stops being that by itself.
    ///
    /// - Parameters:
    ///   - info: The core's reply or forward draft.
    ///   - mode: The new mode.
    ///   - targetID: The message answered.
    public func retarget(_ info: DraftInfo, mode: QuickReplyMode, targetID: UInt64) {
        let adds: Bool = mode.kind == self.mode.kind ? compose.addsSignature : compose.account?.signs(mode.kind) ?? false
        let answeredBefore: UInt64 = self.targetID
        self.mode = mode
        self.targetID = targetID
        compose.forwardOf = Self.forwardOf(mode: mode, target: targetID)
        original = info.markdown
        hasTail = true
        let fresh: ComposeDraft = Self.committingRecipients(ComposeDraft(info: info))
        // The files of an encrypted original the user put in go with it.
        let own: [ComposeAttachment] = ownFiles
        let mayKeepOriginals: Bool = mayKeepOriginalFiles
        if carriesUnknownFiles {
            compose.noteFilesLeft(of: answeredBefore)
        }
        hasUnknownFiles = false
        knowsFilesLeft = false
        askedToCheckFor = nil
        compose.includedOriginal = nil
        compose.originalChoices += 1
        coreAttachmentIDs = Set(fresh.attachments.map(\.id))
        // What a new box for this mode and message starts with: switching
        // alone leaves the reply untouched, so it is not saved as a draft.
        let start: ComposeDraft = compose.initialDraft
        let startAccount: AccountInfo? = compose.accounts.first { $0.id == start.accountID }
        compose.startsFresh(
            with: Self.answering(
                fresh, from: start, attachments: fresh.attachments,
                markdown: QuickReplyText.tail(
                    original: original,
                    signature: startAccount?.draftSignature(
                        for: mode.kind.layout(originalApart: fresh.quoted != nil),
                        adds: startAccount?.signs(mode.kind) ?? false) ?? .none),
                addsSignature: startAccount?.signs(mode.kind) ?? false))
        let staysLocked: Bool = compose.draft.encrypts
        var switched: ComposeDraft = Self.answering(
            fresh, from: compose.draft, attachments: fresh.attachments + own,
            markdown: QuickReplyText.join(user: userText, tail: tail(adding: adds)), addsSignature: adds)
        switched.encrypts = switched.encrypts || staysLocked
        // Approved for this answer, they are still not known for the next.
        switched.mayHoldOriginal = mayKeepOriginals || (switched.encrypts && switched.mayHoldOriginal)
        compose.draft = switched
        if mayKeepOriginals {
            compose.wasAskedToCheck = false
        }
    }

    /// A draft switched to another mode or message: what the core's draft
    /// decides (recipients, subject, the message answered or forwarded, the
    /// quoted original) replaces the draft's own; the sending account and
    /// address stay.
    ///
    /// - Parameters:
    ///   - fresh: The core's draft for the new mode and message.
    ///   - draft: The draft to switch.
    ///   - attachments: Its attachments afterwards.
    ///   - markdown: Its Markdown afterwards.
    ///   - addsSignature: Whether it is sent with the signature afterwards.
    /// - Returns: The switched draft.
    private static func answering(
        _ fresh: ComposeDraft, from draft: ComposeDraft, attachments: [ComposeAttachment], markdown: String,
        addsSignature: Bool
    ) -> ComposeDraft {
        var draft: ComposeDraft = draft
        draft.to = fresh.to
        draft.cc = fresh.cc
        draft.bcc = fresh.bcc
        draft.subject = fresh.subject
        draft.inReplyTo = fresh.inReplyTo
        draft.forwardOf = fresh.forwardOf
        draft.quoted = fresh.quoted
        draft.answersEncrypted = fresh.answersEncrypted
        draft.encrypts = fresh.encrypts
        draft.attachments = attachments
        draft.markdown = markdown
        draft.addsSignature = addsSignature
        return draft
    }

    /// Remove an attachment; an inline image's references leave the box's text too.
    ///
    /// - Parameter id: The attachment.
    public func removeAttachment(_ id: UUID) {
        compose.removeAttachment(id)
        if let user = QuickReplyText.userPart(of: compose.draft.markdown, tail: tail) {
            userText = user
        }
    }

    /// "Include unencrypted" or "Remove" in the row about an encrypted
    /// original: the original goes into the draft or out of it.
    public func toggleEncryptedOriginal() async {
        await changeOriginal {
            if self.compose.sendsEncryptedOriginal {
                await self.compose.removeEncryptedOriginal()
            } else {
                await self.compose.includeEncryptedOriginal()
            }
        }
    }

    /// A click on the lock, `⌥⌘E` or "Don’t encrypt" (`ComposeModel.toggleEncryption`),
    /// which may put the original in or take it out.
    public func toggleEncryption() async {
        await changeOriginal { await self.compose.toggleEncryption() }
    }

    /// Carry out a change that may put the original into the draft or take
    /// it out, and write the tail again, as the place of the signature may
    /// change. The text is left alone when the box left its reader
    /// meanwhile: a compose window may be editing it.
    ///
    /// - Parameter change: The change.
    private func changeOriginal(_ change: () async -> Void) async {
        let opening: Int = closings
        await change()
        guard closings == opening else {
            return
        }
        if hasTail {
            rejoin()
        } else {
            userText = compose.draft.markdown
        }
    }

    /// Put the user's text and the tail for the current account back into
    /// the draft (after the From menu changed the account by keyboard).
    public func syncTail() {
        rejoin()
    }

    /// The message a quick reply's saved draft is linked to as a forward.
    ///
    /// - Parameters:
    ///   - mode: The mode.
    ///   - target: The message answered.
    /// - Returns: The target for a forward, else `nil` (a reply is found by `inReplyTo`).
    static func forwardOf(mode: QuickReplyMode, target: UInt64) -> UInt64? {
        switch mode {
        case .forward:
            return target
        case .reply, .replyAll:
            return nil
        }
    }

    /// Put the user's text and the current tail back into the draft.
    private func rejoin() {
        compose.setMarkdown(QuickReplyText.join(user: userText, tail: tail))
    }
}
