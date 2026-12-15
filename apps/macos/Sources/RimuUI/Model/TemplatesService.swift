import Foundation
import RimuCore

/// The message templates of the core, as the app uses them (part of
/// `MailService`): texts the person writes often, the same for every
/// account, with the files kept with them.
///
/// Every call but the two pure ones blocks on the store; call them off the
/// main thread.
public protocol TemplatesService: AnyObject, Sendable {
    /// Every template, sorted by name.
    ///
    /// - Returns: The templates with their files.
    /// - Throws: `RimuError` when the store fails.
    func templates() throws -> [TemplateInfo]

    /// Save a new template or replace a stored one.
    ///
    /// - Parameters:
    ///   - id: The template to replace, or `nil` for a new one.
    ///   - name: Its name; two templates cannot share one (letter case and spaces around it ignored).
    ///   - subject: Its subject; may be empty.
    ///   - markdown: Its text.
    ///   - files: Its files, in order (from `storeTemplateFile` or a stored template).
    /// - Returns: The saved template, or why it was not saved.
    /// - Throws: `RimuError` when the store fails.
    func saveTemplate(
        id: Int64?, name: String, subject: String, markdown: String, files: [TemplateFileInfo]
    ) throws -> SaveTemplateResult

    /// Delete a template. Its files' copies stay until `collectTemplateFiles`.
    ///
    /// - Parameter id: The template.
    /// - Returns: The template as it was, or `nil` when there was none.
    /// - Throws: `RimuError` when the store fails.
    func removeTemplate(id: Int64) throws -> TemplateInfo?

    /// Bring a removed template back (Undo).
    ///
    /// - Parameter template: What `removeTemplate` returned.
    /// - Returns: `false` when its name is taken meanwhile or a file's copy is gone.
    /// - Throws: `RimuError` when the store fails.
    func restoreTemplate(template: TemplateInfo) throws -> Bool

    /// Keep a copy of a file for a template that is being edited.
    ///
    /// - Parameters:
    ///   - filename: The file's name.
    ///   - mime: Its type.
    ///   - data: Its bytes.
    /// - Returns: The file as a template lists it.
    /// - Throws: `RimuError` when the copy cannot be written.
    func storeTemplateFile(filename: String, mime: String, data: Data) throws -> TemplateFileInfo

    /// The bytes of a template's file.
    ///
    /// - Parameter key: The file's key.
    /// - Returns: The bytes, or `nil` when the copy is gone.
    /// - Throws: `RimuError` when the file cannot be read.
    func templateFileData(key: String) throws -> Data?

    /// Delete the copies no template uses.
    ///
    /// - Parameter keep: Keys to keep although no template lists them (an
    ///   open editor's files, a removed template that can still come back).
    /// - Returns: How many copies were deleted.
    /// - Throws: `RimuError` when the store fails.
    func collectTemplateFiles(keep: [String]) throws -> UInt32

    /// The most bytes of files one template can hold.
    ///
    /// - Returns: The limit.
    func templateFilesLimit() -> UInt64

    /// How to address a person by name. Pure.
    ///
    /// - Parameters:
    ///   - displayName: The name on their address, if any.
    ///   - address: Their address.
    ///   - answeredMarkdown: In a reply, the text of the message being answered.
    /// - Returns: Their first and full name, each `nil` when it cannot be told.
    func recipientName(displayName: String?, address: String, answeredMarkdown: String?) -> RecipientNameInfo
}
