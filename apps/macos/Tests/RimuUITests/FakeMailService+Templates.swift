import Foundation
import RimuCore
import RimuUI

/// The templates of the in-memory `MailService`, with the store's rules:
/// names unique ignoring case and spaces around them, sorted by name, files
/// kept by key until collected, 25 MB of files for one template. Calls are
/// kept here and not in the fake's call log, so tests that compare that log
/// are not affected.
final class FakeTemplateStore: @unchecked Sendable {
    /// The most bytes of files one template holds.
    static let filesLimit: UInt64 = 25 * 1024 * 1024

    /// Guards all mutable state.
    private let lock: NSLock = NSLock()
    /// The stored templates.
    private var stored: [TemplateInfo] = []
    /// The kept copies of files, by key.
    private var fileData: [String: Data] = [:]
    /// The id the next new template gets.
    private var nextID: Int64 = 1
    /// The number the next file's key is made of.
    private var nextKey: Int = 1
    /// The error every storing call throws, if set.
    private var failure: RimuError?
    /// The `keep` lists `collect` was called with, in order.
    private var collected: [[String]] = []
    /// Called before the templates are listed, outside the lock (a list read that is slow).
    private var listHook: (@Sendable () -> Void)?
    /// Called before a template is saved, outside the lock (a store that is slow).
    private var saveHook: (@Sendable () -> Void)?
    /// Called with a file's name before it is kept, outside the lock (a copy that is slow, or fails).
    private var fileHook: (@Sendable (String) throws -> Void)?

    /// Have something called before every file that is kept.
    ///
    /// - Parameter hook: What is called, with the file's name; what it throws the copy throws.
    func beforeStoringFile(_ hook: @escaping @Sendable (String) throws -> Void) {
        lock.withLock { fileHook = hook }
    }

    /// Have something called before every template that is saved.
    ///
    /// - Parameter hook: What is called.
    func beforeSave(_ hook: @escaping @Sendable () -> Void) {
        lock.withLock { saveHook = hook }
    }

    /// Have something called before the templates are listed.
    ///
    /// - Parameter hook: What is called; `nil` for nothing any more.
    func beforeListing(_ hook: (@Sendable () -> Void)?) {
        lock.withLock { listHook = hook }
    }

    /// Make every storing call fail, or stop failing.
    ///
    /// - Parameter error: The error to throw; `nil` to succeed again.
    func fail(with error: RimuError?) {
        lock.withLock { failure = error }
    }

    /// The `keep` lists `collect` was called with, in order.
    var collectCalls: [[String]] {
        lock.withLock { collected }
    }

    /// The keys of the copies that are kept now, sorted.
    var keptKeys: [String] {
        lock.withLock { fileData.keys.sorted() }
    }

    /// The key two names are compared by.
    ///
    /// - Parameter name: A name.
    /// - Returns: The name trimmed and in lower case.
    private static func key(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// See `TemplatesService.templates()`.
    ///
    /// - Returns: The templates by name.
    func templates() throws -> [TemplateInfo] {
        lock.withLock { listHook }?()
        return try lock.withLock {
            if let failure { throw failure }
            return stored.sorted { (Self.key($0.name), $0.id) < (Self.key($1.name), $1.id) }
        }
    }

    /// See `TemplatesService.saveTemplate(id:name:subject:markdown:files:)`.
    ///
    /// - Parameters:
    ///   - id: The template to replace, or `nil`.
    ///   - name: Its name.
    ///   - subject: Its subject.
    ///   - markdown: Its text.
    ///   - files: Its files.
    /// - Returns: The saved template, or why it was not saved.
    func save(
        id: Int64?, name: String, subject: String, markdown: String, files: [TemplateFileInfo]
    ) throws -> SaveTemplateResult {
        lock.withLock { saveHook }?()
        return try lock.withLock {
            if let failure { throw failure }
            let trimmed: String = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .emptyName
            }
            if let id, !stored.contains(where: { $0.id == id }) {
                return .missing
            }
            if stored.contains(where: { $0.id != id && Self.key($0.name) == Self.key(trimmed) }) {
                return .nameTaken
            }
            guard files.allSatisfy({ fileData[$0.key] != nil }) else {
                return .missingFile
            }
            guard files.reduce(0, { $0 + $1.size }) <= Self.filesLimit else {
                return .tooLarge
            }
            let template: TemplateInfo = TemplateInfo(
                id: id ?? nextID, name: trimmed, subject: subject, markdown: markdown, files: files)
            if id == nil {
                nextID += 1
            }
            stored.removeAll { $0.id == template.id }
            stored.append(template)
            return .saved(template: template)
        }
    }

    /// See `TemplatesService.removeTemplate(id:)`.
    ///
    /// - Parameter id: The template.
    /// - Returns: The template as it was.
    func remove(id: Int64) throws -> TemplateInfo? {
        try lock.withLock {
            if let failure { throw failure }
            let removed: TemplateInfo? = stored.first { $0.id == id }
            stored.removeAll { $0.id == id }
            return removed
        }
    }

    /// See `TemplatesService.restoreTemplate(template:)`.
    ///
    /// - Parameter template: The removed template.
    /// - Returns: Whether it is back.
    func restore(_ template: TemplateInfo) throws -> Bool {
        try lock.withLock {
            if let failure { throw failure }
            guard !stored.contains(where: { $0.id == template.id || Self.key($0.name) == Self.key(template.name) }),
                template.files.allSatisfy({ fileData[$0.key] != nil })
            else {
                return false
            }
            stored.append(template)
            return true
        }
    }

    /// See `TemplatesService.storeTemplateFile(filename:mime:data:)`.
    ///
    /// - Parameters:
    ///   - filename: The file's name.
    ///   - mime: Its type.
    ///   - data: Its bytes.
    /// - Returns: The kept file.
    func storeFile(filename: String, mime: String, data: Data) throws -> TemplateFileInfo {
        try lock.withLock { fileHook }?(filename)
        return try lock.withLock {
            if let failure { throw failure }
            let key: String = String(format: "%08x", nextKey)
            nextKey += 1
            fileData[key] = data
            return TemplateFileInfo(filename: filename, mime: mime, size: UInt64(data.count), key: key)
        }
    }

    /// Keep a copy that claims a size without holding that many bytes (for the limit).
    ///
    /// - Parameters:
    ///   - filename: The file's name.
    ///   - size: The size it claims.
    /// - Returns: The kept file.
    func storeHollowFile(filename: String, size: UInt64) -> TemplateFileInfo {
        lock.withLock {
            let key: String = String(format: "%08x", nextKey)
            nextKey += 1
            fileData[key] = Data()
            return TemplateFileInfo(filename: filename, mime: "application/octet-stream", size: size, key: key)
        }
    }

    /// See `TemplatesService.templateFileData(key:)`.
    ///
    /// - Parameter key: The file's key.
    /// - Returns: Its bytes.
    func data(key: String) -> Data? {
        lock.withLock { fileData[key] }
    }

    /// Drop copies, as when the files are gone from the disk.
    ///
    /// - Parameter key: The file's key; `nil` for every file.
    func loseFiles(_ key: String? = nil) {
        lock.withLock {
            if let key {
                fileData[key] = nil
            } else {
                fileData = [:]
            }
        }
    }

    /// See `TemplatesService.collectTemplateFiles(keep:)`.
    ///
    /// - Parameter keep: Keys to keep.
    /// - Returns: How many copies were deleted.
    func collect(keep: [String]) -> UInt32 {
        lock.withLock {
            collected.append(keep.sorted())
            let used: Set<String> = Set(stored.flatMap { $0.files.map(\.key) }).union(keep)
            let gone: [String] = fileData.keys.filter { !used.contains($0) }
            for key in gone {
                fileData[key] = nil
            }
            return UInt32(gone.count)
        }
    }
}

extension FakeMailService {
    /// See `TemplatesService.templates()`.
    ///
    /// - Returns: The templates by name.
    func templates() throws -> [TemplateInfo] {
        try refuseRead("templates")
        return try templateStore.templates()
    }

    /// See `TemplatesService.saveTemplate(id:name:subject:markdown:files:)`.
    ///
    /// - Parameters:
    ///   - id: The template to replace, or `nil`.
    ///   - name: Its name.
    ///   - subject: Its subject.
    ///   - markdown: Its text.
    ///   - files: Its files.
    /// - Returns: The saved template, or why it was not saved.
    func saveTemplate(
        id: Int64?, name: String, subject: String, markdown: String, files: [TemplateFileInfo]
    ) throws -> SaveTemplateResult {
        try templateStore.save(id: id, name: name, subject: subject, markdown: markdown, files: files)
    }

    /// See `TemplatesService.removeTemplate(id:)`.
    ///
    /// - Parameter id: The template.
    /// - Returns: The template as it was.
    func removeTemplate(id: Int64) throws -> TemplateInfo? {
        try templateStore.remove(id: id)
    }

    /// See `TemplatesService.restoreTemplate(template:)`.
    ///
    /// - Parameter template: The removed template.
    /// - Returns: Whether it is back.
    func restoreTemplate(template: TemplateInfo) throws -> Bool {
        try templateStore.restore(template)
    }

    /// See `TemplatesService.storeTemplateFile(filename:mime:data:)`.
    ///
    /// - Parameters:
    ///   - filename: The file's name.
    ///   - mime: Its type.
    ///   - data: Its bytes.
    /// - Returns: The kept file.
    func storeTemplateFile(filename: String, mime: String, data: Data) throws -> TemplateFileInfo {
        try templateStore.storeFile(filename: filename, mime: mime, data: data)
    }

    /// See `TemplatesService.templateFileData(key:)`.
    ///
    /// - Parameter key: The file's key.
    /// - Returns: Its bytes.
    func templateFileData(key: String) throws -> Data? {
        templateFileHook?()
        return templateStore.data(key: key)
    }

    /// See `TemplatesService.collectTemplateFiles(keep:)`.
    ///
    /// - Parameter keep: Keys to keep.
    /// - Returns: How many copies were deleted.
    func collectTemplateFiles(keep: [String]) throws -> UInt32 {
        templateStore.collect(keep: keep)
    }

    /// See `TemplatesService.templateFilesLimit()`.
    ///
    /// - Returns: 25 MB.
    func templateFilesLimit() -> UInt64 {
        FakeTemplateStore.filesLimit
    }

    /// See `AttachmentMentionService.ownMarkdown(markdown:signature:)`. A
    /// rough stand-in for the core's rules: quoted lines, lines ending in
    /// "wrote:" and everything from a `-- ` line on are left out.
    ///
    /// - Parameters:
    ///   - markdown: The draft's text.
    ///   - signature: Unused.
    /// - Returns: The remaining lines, trimmed.
    func ownMarkdown(markdown: String, signature: String?) -> String {
        var own: [String] = []
        for line in markdown.components(separatedBy: "\n") {
            if line == "-- " || line == "--" {
                break
            }
            if line.hasPrefix(">") || line.hasSuffix("wrote:") {
                continue
            }
            own.append(line)
        }
        return own.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// See `TemplatesService.recipientName(displayName:address:answeredMarkdown:)`.
    /// A rough stand-in for the core's rules: the display name's first word
    /// and the whole name; without a name, the last line of the answered
    /// text when it is one word; else nothing.
    ///
    /// - Parameters:
    ///   - displayName: The name on their address.
    ///   - address: Their address.
    ///   - answeredMarkdown: The text being answered.
    /// - Returns: Their names.
    func recipientName(displayName: String?, address: String, answeredMarkdown: String?) -> RecipientNameInfo {
        let name: String = (displayName ?? "").trimmingCharacters(in: .whitespaces)
        if !name.isEmpty, !name.contains("@") {
            return RecipientNameInfo(first: name.split(separator: " ").first.map(String.init), full: name)
        }
        let signed: String? = answeredMarkdown?.split(whereSeparator: \.isNewline).last.map(String.init)
        if let signed, !signed.contains(" "), !signed.isEmpty {
            return RecipientNameInfo(first: signed, full: signed)
        }
        return RecipientNameInfo(first: nil, full: nil)
    }
}
