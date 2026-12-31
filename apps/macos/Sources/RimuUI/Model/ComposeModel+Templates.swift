import Foundation
import RimuCore

/// Templates in a draft: the menu, inserting one with its fields filled and
/// its files attached, and saving the written text as a template.
extension ComposeModel {
    // MARK: The menu

    /// Read the templates off the main thread (the menu and the palette list them).
    ///
    /// - Returns: The templates by name; the last list when the store fails.
    @discardableResult
    public func loadTemplates() async -> [TemplateInfo] {
        let service: MailService = mailService
        if let loaded = try? await Background.run({ try service.templates() }) {
            templates.list = TemplateText.sorted(loaded)
        }
        return templates.list
    }

    /// Open the Templates menu on its first line, or close it when it is open.
    public func toggleTemplatesMenu() async {
        guard !templates.isMenuOpen else {
            closeTemplatesMenu()
            return
        }
        closeFromMenu()
        await loadTemplates()
        templates.highlighted = templates.choosable.first
        templates.isMenuOpen = true
    }

    /// Close the Templates menu.
    public func closeTemplatesMenu() {
        templates.isMenuOpen = false
        templates.highlighted = nil
    }

    /// Highlight a line of the menu (the pointer).
    ///
    /// - Parameter id: The line.
    public func highlightTemplatesRow(_ id: String) {
        templates.highlighted = id
    }

    /// Move the menu's highlight (the arrows), stopping at its ends.
    ///
    /// - Parameter delta: Steps; positive moves down.
    public func moveTemplatesMenu(_ delta: Int) {
        let ids: [String] = templates.choosable
        guard !ids.isEmpty else {
            return
        }
        let current: Int = templates.highlighted.flatMap(ids.firstIndex(of:)) ?? (delta > 0 ? -1 : ids.count)
        templates.highlighted = ids[min(max(current + delta, 0), ids.count - 1)]
    }

    /// Choose a line of the menu: a template is inserted, "Save as
    /// Template…" opens the editor on the written text, "Edit Templates…"
    /// shows Settings › Templates.
    ///
    /// - Parameter id: The line; `nil` takes the highlighted one.
    public func chooseTemplatesRow(_ id: String? = nil) async {
        guard let chosen = id ?? templates.highlighted else {
            return
        }
        closeTemplatesMenu()
        if chosen == ComposeTemplates.saveAsID {
            templates.onSaveAs?(templatePrefill)
        } else if chosen == ComposeTemplates.editID {
            templates.onEdit?()
        } else if let template = templates.list.first(where: { ComposeTemplates.itemID($0.id) == chosen }) {
            await insertTemplate(template)
        }
    }

    /// A compose key while the Templates menu is open.
    ///
    /// - Parameter key: The key.
    /// - Returns: What the window should do, or `nil` for a key the menu does not take.
    func handleTemplatesMenu(_ key: ComposeKey) -> ComposeKeyOutcome? {
        switch key {
        case .up:
            moveTemplatesMenu(-1)
            return .handled
        case .down:
            moveTemplatesMenu(1)
            return .handled
        case .accept:
            Task { await self.chooseTemplatesRow() }
            return .handled
        case .escape:
            closeTemplatesMenu()
            return .handled
        case .tab, .send, .toggleZen, .togglePreview, .toggleEncryption:
            return nil
        }
    }

    // MARK: Inserting

    /// Put a template into the message: its text at the cursor in place of
    /// the selection, as one edit that Undo takes back; its subject when the
    /// message has none; its files as attachments unless a file with the
    /// same name and size is attached already. Fields are filled first;
    /// with nobody in To the fields about that person stay in the text
    /// until the first person is added. A Send meanwhile waits for the
    /// text and the files (`additionsEnded`).
    ///
    /// - Parameter template: The template.
    public func insertTemplate(_ template: TemplateInfo) async {
        await startInserting(template).value
    }

    /// Begin `insertTemplate`: a Send waits for the template from here on,
    /// also before the task runs.
    ///
    /// - Parameter template: The template.
    /// - Returns: The insertion's task.
    func startInserting(_ template: TemplateInfo) -> Task<Void, Never> {
        beginAddition()
        let place: UUID = insertions.reserve()
        return Task {
            await finishInserting(template, at: place)
            insertions.giveUp(place)
            endAddition()
        }
    }

    /// Fill a template's fields and put its text and files into the message.
    ///
    /// - Parameters:
    ///   - template: The template.
    ///   - place: Its place among the insertions.
    private func finishInserting(_ template: TemplateInfo, at place: UUID) async {
        let values: TemplateFieldValues = await templateFieldValues()
        guard await handOffEnded() else {
            return
        }
        let filled: FilledTemplate = TemplateFilling.fill(template, with: values)
        if draft.subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !filled.subject.isEmpty {
            draft.subject = filled.subject
        }
        if !filled.waiting.isEmpty, TemplateFilling.firstRecipient(in: draft.to) == nil {
            templates.waitsForRecipient = true
        }
        insertions.fill(place, with: filled.markdown)
        await attachTemplateFiles(template.files)
    }

    /// The values of this message's fields: the sender's from the address it
    /// is sent from, today's date, and the first person in To.
    ///
    /// - Returns: The values that are known.
    func templateFieldValues() async -> TemplateFieldValues {
        let service: MailService = mailService
        let from: SenderAddressInfo? = currentFrom
        let mine: TemplateFieldValues = TemplateFilling.myValues(
            displayName: from?.displayName ?? account?.displayName ?? "", address: from?.email ?? account?.email ?? "",
            service: service, now: templates.now())
        guard let person = TemplateFilling.firstRecipient(in: draft.to) else {
            return mine
        }
        // A reply quotes in its text (one saved by an earlier version) or carries its original apart.
        let answered: String? =
            draft.kind == .reply
            ? TemplateFilling.quotedMessage(in: draft.markdown)
                ?? draft.quoted.flatMap { TemplateFilling.quotedMessage(in: $0.text) }
            : nil
        let theirs: TemplateFieldValues = await Background.value {
            // The To field holds bare addresses: the name comes from the people the user wrote with.
            let known: String? =
                person.displayName
                ?? (try? service.suggestRecipients(typed: person.address, limit: 5))?
                .first { SenderAddresses.same($0.email, person.address) }?.name
            return TemplateFilling.theirValues(
                displayName: known, address: person.address, answered: answered, service: service)
        }
        return mine.merging(theirs)
    }

    /// Attach a template's files, leaving out those already attached (same
    /// name and size) and further copies of the same file. A file that cannot
    /// be read is left out and said so, unless it was attached meanwhile; a
    /// file of the same name in this template may hold something else.
    ///
    /// - Parameter files: The template's files.
    func attachTemplateFiles(_ files: [TemplateFileInfo]) async {
        let wanted: [TemplateFileInfo] = files.filter { !hasAttachment(named: $0.filename, size: $0.size) }
        guard !wanted.isEmpty else {
            return
        }
        let service: MailService = mailService
        let read: [IncomingFile?] = await Background.value {
            wanted.map { file in
                (try? service.templateFileData(key: file.key)).flatMap { $0 }.map {
                    IncomingFile(filename: file.filename, mime: file.mime, data: $0)
                }
            }
        }
        guard await handOffEnded() else {
            return
        }
        // Another template may have brought the same file while these were read.
        var missing: [IncomingFile] = []
        for file in read.compactMap({ $0 }) where !hasAttachment(named: file.filename, size: UInt64(file.data.count)) {
            if !missing.contains(where: { $0.filename == file.filename && $0.data == file.data }) {
                missing.append(file)
            }
        }
        let isLeftOut: Bool = zip(wanted, read).contains { file, data in
            data == nil && !hasAttachment(named: file.filename, size: file.size)
        }
        if !missing.isEmpty {
            _ = attach(missing)
        }
        if isLeftOut {
            additionFailed("A file of the template could not be read and was left out.")
        }
    }

    /// Whether a file is attached already.
    ///
    /// - Parameters:
    ///   - name: Its name.
    ///   - size: Its size in bytes.
    /// - Returns: Whether one with both is.
    private func hasAttachment(named name: String, size: UInt64) -> Bool {
        draft.attachments.contains { $0.filename == name && UInt64($0.data.count) == size }
    }

    /// After a change of the draft: when To gets its first person while an
    /// inserted template's fields about that person are still in the text or
    /// the subject, they are filled now. A field the user rewrote is no
    /// longer a field and stays as it is.
    ///
    /// - Parameter old: The draft before the change.
    func templateDraftChanged(from old: ComposeDraft) {
        guard templates.waitsForRecipient, templates.fillsLater, old.to != draft.to,
            TemplateFilling.firstRecipient(in: old.to) == nil, TemplateFilling.firstRecipient(in: draft.to) != nil
        else {
            return
        }
        templates.waitsForRecipient = false
        Task { [weak self] in
            guard let self else {
                return
            }
            let values: TemplateFieldValues = TemplateFieldValues(await self.templateFieldValues().values.filter { $0.key.isTheirs })
            guard await self.handOffEnded() else {
                return
            }
            let markdown: String = TemplateFields.fill(self.draft.markdown, with: values)
            let subject: String = TemplateFields.fill(self.draft.subject, with: values)
            if markdown != self.draft.markdown {
                self.draft.markdown = markdown
            }
            if subject != self.draft.subject {
                self.draft.subject = subject
            }
        }
    }

    // MARK: Save as Template…

    /// What "Save as Template…" fills the editor with: the user's own text
    /// (a quick reply's typed text; else the draft without the quoted
    /// message and the signature) and, for a new message, its subject. The
    /// message's files are not taken.
    public var templatePrefill: TemplatePrefill {
        let signature: String = writtenSignature.text
        let own: String =
            attachmentWarning.ownText?()
            ?? mailService.ownMarkdown(
                markdown: draft.markdown,
                signature: signature.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : signature)
        return TemplatePrefill(
            subject: draft.kind == .new ? draft.subject : "",
            markdown: own.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
