import Foundation
import RimuCore

/// Templates: each call forwards to the method of the same name on `Rimu`.
extension RimuMailService {
    /// Forwards to `Rimu.templates()`.
    ///
    /// - Returns: The templates by name.
    public func templates() throws -> [TemplateInfo] {
        try core.templates()
    }

    /// Forwards to `Rimu.saveTemplate(id:name:subject:markdown:files:)`.
    ///
    /// - Parameters:
    ///   - id: The template to replace, or `nil`.
    ///   - name: Its name.
    ///   - subject: Its subject.
    ///   - markdown: Its text.
    ///   - files: Its files.
    /// - Returns: The saved template, or why it was not saved.
    public func saveTemplate(
        id: Int64?, name: String, subject: String, markdown: String, files: [TemplateFileInfo]
    ) throws -> SaveTemplateResult {
        try core.saveTemplate(id: id, name: name, subject: subject, markdown: markdown, files: files)
    }

    /// Forwards to `Rimu.removeTemplate(id:)`.
    ///
    /// - Parameter id: The template.
    /// - Returns: The template as it was.
    public func removeTemplate(id: Int64) throws -> TemplateInfo? {
        try core.removeTemplate(id: id)
    }

    /// Forwards to `Rimu.restoreTemplate(template:)`.
    ///
    /// - Parameter template: The removed template.
    /// - Returns: Whether it is back.
    public func restoreTemplate(template: TemplateInfo) throws -> Bool {
        try core.restoreTemplate(template: template)
    }

    /// Forwards to `Rimu.storeTemplateFile(filename:mime:data:)`.
    ///
    /// - Parameters:
    ///   - filename: The file's name.
    ///   - mime: Its type.
    ///   - data: Its bytes.
    /// - Returns: The kept file.
    public func storeTemplateFile(filename: String, mime: String, data: Data) throws -> TemplateFileInfo {
        try core.storeTemplateFile(filename: filename, mime: mime, data: data)
    }

    /// Forwards to `Rimu.templateFileData(key:)`.
    ///
    /// - Parameter key: The file's key.
    /// - Returns: Its bytes.
    public func templateFileData(key: String) throws -> Data? {
        try core.templateFileData(key: key)
    }

    /// Forwards to `Rimu.collectTemplateFiles(keep:)`.
    ///
    /// - Parameter keep: Keys to keep.
    /// - Returns: How many copies were deleted.
    public func collectTemplateFiles(keep: [String]) throws -> UInt32 {
        try core.collectTemplateFiles(keep: keep)
    }

    /// Forwards to `Rimu.templateFilesLimit()`.
    ///
    /// - Returns: The limit in bytes.
    public func templateFilesLimit() -> UInt64 {
        core.templateFilesLimit()
    }

    /// Forwards to `Rimu.ownMarkdown(markdown:signature:)`.
    ///
    /// - Parameters:
    ///   - markdown: The draft's text.
    ///   - signature: The signature written into it.
    /// - Returns: The user's own lines.
    public func ownMarkdown(markdown: String, signature: String?) -> String {
        core.ownMarkdown(markdown: markdown, signature: signature)
    }

    /// Forwards to `Rimu.recipientName(displayName:address:answeredMarkdown:)`.
    ///
    /// - Parameters:
    ///   - displayName: The name on their address.
    ///   - address: Their address.
    ///   - answeredMarkdown: The text being answered.
    /// - Returns: Their names.
    public func recipientName(displayName: String?, address: String, answeredMarkdown: String?) -> RecipientNameInfo {
        core.recipientName(displayName: displayName, address: address, answeredMarkdown: answeredMarkdown)
    }
}
