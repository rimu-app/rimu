import Foundation
import RimuCore

/// Settings › Templates: the list, the editor and removing with undo.
extension AppModel {
    /// The lines of the editor's "Insert Field" menu: the fields about the
    /// person written to with the mock's examples, then the sender's with the
    /// name of the account new mail is written from, and today's date.
    var templateFieldRows: [TemplateFieldMenuRow] {
        let account: AccountInfo? = newMailAccount ?? sidebar.accounts.first
        let mine: TemplateFieldValues = TemplateFilling.myValues(
            displayName: account?.displayName ?? "", address: account?.email ?? "", service: service)
        let examples: [TemplateField: String] = [
            .firstName: "Anna", .fullName: "Anna Petrova", .emailAddress: "anna@petrova.studio",
        ]
        return TemplateField.allCases.map { field in
            TemplateFieldMenuRow(
                field: field, example: examples[field] ?? mine[field] ?? "", startsGroup: field == .myFirstName)
        }
    }

    /// Open the editor on a new template ("Add template"), optionally filled
    /// from a message ("Save as Template…").
    ///
    /// - Parameter prefill: What the template starts with.
    public func beginAddTemplate(prefill: TemplatePrefill = TemplatePrefill()) {
        templates.editor = TemplateEditorModel(prefill: prefill, fieldRows: templateFieldRows)
    }

    /// Open the editor on a stored template ("Edit", a double-click on its row).
    ///
    /// - Parameter id: The template.
    public func beginEditTemplate(_ id: Int64) {
        guard let template = templates.templates.first(where: { $0.id == id }) else {
            return
        }
        templates.editor = TemplateEditorModel(template: template, fieldRows: templateFieldRows)
    }

    /// Close the editor without saving (Cancel, Esc); copies of files it
    /// attached and did not save are deleted.
    public func cancelTemplateEditor() {
        templates.editor = nil
        collectTemplateFiles()
    }

    /// Save the editor's template (Save, Return) and close the editor, which
    /// is locked meanwhile. Files still being chosen or attached are waited for: when
    /// one cannot be, nothing is saved, and Cancel meanwhile saves nothing
    /// either. A name another template has, or files over the limit, keep the
    /// editor open and say so in it; a failure of the store does too.
    public func saveTemplateEditor() async {
        guard let editor = templates.editor, editor.canSave else {
            return
        }
        editor.beginSaving()
        guard await editor.filesAttached(), templates.editor === editor else {
            editor.endSaving()
            return
        }
        let (id, name, subject, markdown, files): (Int64?, String, String, String, [TemplateFileInfo]) = (
            editor.templateID, editor.name, editor.subject, editor.markdown, editor.files
        )
        let service: MailService = self.service
        let result: SaveTemplateResult
        do {
            result = try await Background.run {
                try service.saveTemplate(id: id, name: name, subject: subject, markdown: markdown, files: files)
            }
        } catch {
            editor.endSaving()
            editor.problem = "Could not save the template: \(ErrorText.describe(error))"
            return
        }
        editor.endSaving()
        switch result {
        case .saved:
            if templates.editor === editor {
                templates.editor = nil
            }
            await templates.load()
            await collectTemplateFilesNow()
        case .nameTaken:
            editor.problem = TemplateText.nameTaken
        case .missing:
            editor.problem = TemplateText.gone
        case .emptyName:
            // Save is unavailable without a name; nothing to say.
            return
        case .tooLarge:
            editor.problem = TemplateText.tooLarge
        case .missingFile:
            editor.problem = TemplateText.fileGone
        }
        if templates.editor === editor, let problem = editor.problem {
            Announcer.say(problem)
        }
    }

    /// Let the user choose files and keep copies of them with the template
    /// being edited ("Attach File"). A file that would take the template over
    /// 25 MB is not added and the editor says so. During a save nothing opens;
    /// a save asked for while the choice is open waits for it.
    ///
    /// - Parameter choose: Asks for the files; none when the user cancels.
    public func attachTemplateFiles(choosing choose: @escaping @MainActor () async -> [URL]) async {
        guard let editor = templates.editor, !editor.isSaving else {
            return
        }
        let attaching: Task<Void, Never> = Task {
            let urls: [URL] = await choose()
            guard templates.editor === editor, !urls.isEmpty else {
                return
            }
            editor.filesChosen()
            await attach(urls, to: editor)
        }
        editor.beginAttaching(attaching)
        await attaching.value
    }

    /// Keep copies of files with a template (`attachTemplateFiles`), one
    /// after the other, until its editor closes.
    ///
    /// - Parameters:
    ///   - urls: The files.
    ///   - editor: The template's editor.
    private func attach(_ urls: [URL], to editor: TemplateEditorModel) async {
        let service: MailService = self.service
        let limit: UInt64 = service.templateFilesLimit()
        for url in urls {
            do {
                let file: IncomingFile = try await Background.run { try IncomingFile.read(url) }
                guard templates.editor === editor else {
                    return
                }
                if editor.fileBytes + UInt64(file.data.count) > limit {
                    editor.attachingFailed(TemplateText.tooLarge)
                    Announcer.say(TemplateText.tooLarge)
                    continue
                }
                let kept: TemplateFileInfo = try await Background.run {
                    try service.storeTemplateFile(filename: file.filename, mime: file.mime, data: file.data)
                }
                guard templates.editor === editor else {
                    collectTemplateFiles()
                    return
                }
                editor.add(kept)
            } catch {
                editor.attachingFailed("Could not read the file: \(ErrorText.describe(error))")
            }
        }
    }

    /// Remove a template at once (its row's "Remove") and offer undo with
    /// the toast "Removed <name>". A failure shows as a notice.
    ///
    /// - Parameter id: The template.
    public func removeTemplate(_ id: Int64) async {
        let service: MailService = self.service
        let removed: TemplateInfo?
        do {
            removed = try await Background.run { try service.removeTemplate(id: id) }
        } catch {
            notice = "Could not remove the template: \(ErrorText.describe(error))"
            return
        }
        await templates.load()
        if let removed {
            undo.present(UndoOffer(kind: .templateRemoved(removed), label: TemplateText.removed(removed.name)))
        }
    }

    /// Undo a removal: the template is back with its files. A failure shows as a notice.
    ///
    /// - Parameter removed: The removed template.
    /// - Returns: Whether it was taken back; a notice says why not.
    func restoreTemplate(_ removed: TemplateInfo) async -> Bool {
        let service: MailService = self.service
        var isBack: Bool = false
        do {
            isBack = try await Background.run { try service.restoreTemplate(template: removed) }
            if !isBack {
                notice = "Could not bring “\(removed.name)” back: another template has its name, or its files are gone."
            }
        } catch {
            notice = "Could not bring the template back: \(ErrorText.describe(error))"
        }
        if let error = await templates.load(), isBack {
            notice = "Could not bring the template back: \(ErrorText.describe(error))"
            isBack = false
        }
        return isBack
    }

    /// Delete the copies of files no template uses, in the background.
    /// Copies of the open editor and of removed templates that undo can
    /// still bring back are kept. Runs at launch and whenever the editor closes.
    func collectTemplateFiles() {
        Task { await collectTemplateFilesNow() }
    }

    /// Delete the copies of template files that nothing refers to, and wait
    /// for it. The keys to keep are read at the moment of the call: those of
    /// the open editor and of removed templates Undo can still bring back.
    func collectTemplateFilesNow() async {
        let keep: [String] = Array(templates.editor?.heldKeys ?? []) + undo.removedTemplateFileKeys
        let service: MailService = self.service
        _ = try? await Background.run { try service.collectTemplateFiles(keep: keep) }
    }

    /// Show Settings on the Templates page ("Edit Templates…").
    public func showTemplatesSettings() {
        settings.select(.templates)
        environment.openSettings()
    }

    /// "Save as Template…": show Settings on the Templates page with the
    /// editor open on a new template filled from a message.
    ///
    /// - Parameter prefill: The message's own text and, for a new message, its subject.
    public func saveAsTemplate(_ prefill: TemplatePrefill) {
        showTemplatesSettings()
        beginAddTemplate(prefill: prefill)
    }
}
