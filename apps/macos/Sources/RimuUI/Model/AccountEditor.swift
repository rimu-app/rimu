import Foundation
import Observation

/// Which field of an account failed to save (Figma "Save failed").
public enum SaveFailure: Equatable, Sendable, CaseIterable {
    /// The label (the name the app shows for the account).
    case label
    /// The display name (the "Name" field: the name on sent mail).
    case displayName
    /// The signature.
    case signature

    /// The Danger banner: "Couldn't save the label", "… the name" or
    /// "… the signature", "Nothing was changed.", "Retry".
    public var banner: BannerContent {
        switch self {
        case .label:
            return BannerContent(kind: .danger, title: "Couldn't save the label", detail: "Nothing was changed.", action: "Retry")
        case .displayName:
            return BannerContent(kind: .danger, title: "Couldn't save the name", detail: "Nothing was changed.", action: "Retry")
        case .signature:
            return BannerContent(kind: .danger, title: "Couldn't save the signature", detail: "Nothing was changed.", action: "Retry")
        }
    }
}

/// The editable details of one account in Settings: the label and the
/// display name each save when committed (Return or leaving the field), the
/// signature a moment after the last edit or when committed. One save is
/// made after the other, so what was typed last is stored last. Saving goes
/// through `saveLabel` and `save`, which update the core and reload the
/// account lists.
@MainActor
@Observable
public final class AccountEditor {
    /// The account.
    public let accountID: Int64
    /// The address, shown read-only.
    public let email: String
    /// The label being edited: the name the app shows for the account; empty for none.
    public var label: String
    /// The Label field's placeholder: what the account is called without a
    /// label (its saved display name, else its address).
    public private(set) var labelPrompt: String
    /// The display name being edited: the name on sent mail.
    public var displayName: String
    /// The signature (Markdown) being edited.
    public private(set) var signature: String
    /// The field whose last save failed, if any.
    public private(set) var saveFailure: SaveFailure?
    /// The pending debounced signature save; exposed so tests can await it.
    @ObservationIgnored public private(set) var pendingSave: Task<Void, Never>?

    /// The last save asked for; the next one waits for it.
    @ObservationIgnored private var lastSave: Task<Void, Never>?
    /// The last saved display name and signature.
    @ObservationIgnored private var saved: (displayName: String, signature: String)
    /// The last saved label.
    @ObservationIgnored private var savedLabel: String
    /// Wait after the last signature edit before saving.
    @ObservationIgnored private let signatureDebounce: Duration
    /// Saves (account, display name, signature); returns whether it worked.
    @ObservationIgnored private let save: @MainActor (Int64, String, String) async -> Bool
    /// Saves (account, label); returns whether it worked.
    @ObservationIgnored private let saveLabel: @MainActor (Int64, String) async -> Bool

    /// Create an editor.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - email: Its address.
    ///   - label: Its label (empty for none).
    ///   - displayName: Its display name.
    ///   - signature: Its signature.
    ///   - signatureDebounce: Wait after the last signature edit before saving.
    ///   - saveLabel: Saves the label; returns whether it worked.
    ///   - save: Saves the display name and signature; returns whether it worked.
    public init(
        accountID: Int64, email: String, label: String, displayName: String, signature: String, signatureDebounce: Duration,
        saveLabel: @escaping @MainActor (Int64, String) async -> Bool,
        save: @escaping @MainActor (Int64, String, String) async -> Bool
    ) {
        self.accountID = accountID
        self.email = email
        self.label = label
        self.labelPrompt = AccountEditor.prompt(displayName: displayName, email: email)
        self.displayName = displayName
        self.signature = signature
        self.saved = (displayName, signature)
        self.savedLabel = label
        self.signatureDebounce = signatureDebounce
        self.saveLabel = saveLabel
        self.save = save
    }

    /// What an account without a label is called.
    ///
    /// - Parameters:
    ///   - displayName: Its saved display name.
    ///   - email: Its address.
    /// - Returns: The display name without surrounding spaces, else the address.
    private static func prompt(displayName: String, email: String) -> String {
        let name: String = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? email : name
    }

    /// Save the label (Return, or the field lost focus) when it changed. On
    /// failure the text stays as typed and `saveFailure` is `.label`.
    public func commitLabel() async {
        await inTurn { await $0.saveLabelIfChanged() }
    }

    /// Make a save once the ones asked for before it are over.
    ///
    /// - Parameter save: Saves what the editor holds then, if that is not saved.
    private func inTurn(_ save: @escaping @MainActor (AccountEditor) async -> Void) async {
        let earlier: Task<Void, Never>? = lastSave
        let turn: Task<Void, Never> = Task {
            await earlier?.value
            await save(self)
        }
        lastSave = turn
        await turn.value
    }

    /// Save the label when it differs from what was last saved (`commitLabel`).
    private func saveLabelIfChanged() async {
        let current: String = label
        guard current != savedLabel else {
            return
        }
        if await saveLabel(accountID, current) {
            savedLabel = current
            if saveFailure == .label {
                saveFailure = nil
            }
        } else {
            saveFailure = .label
        }
    }

    /// Save the display name (Return, or the field lost focus) when it changed.
    public func commitName() async {
        await saveIfChanged()
    }

    /// Change the signature and save it after the debounce.
    ///
    /// - Parameter text: The new signature.
    public func setSignature(_ text: String) {
        signature = text
        pendingSave?.cancel()
        let debounce: Duration = signatureDebounce
        pendingSave = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: debounce)
            } catch {
                return
            }
            await self?.saveIfChanged()
        }
    }

    /// Save the signature now (the editor lost focus).
    public func commitSignature() async {
        pendingSave?.cancel()
        pendingSave = nil
        await saveIfChanged()
    }

    /// Try the failed save again (the banner's Retry): the label, then the
    /// display name and signature.
    public func retrySave() async {
        pendingSave?.cancel()
        pendingSave = nil
        await commitLabel()
        await saveIfChanged()
    }

    /// Save both fields, in turn, when either differs from what was last
    /// saved. On failure the text stays as typed and `saveFailure` names the
    /// field: the display name when it changed, else the signature.
    private func saveIfChanged() async {
        await inTurn { await $0.saveDetailsIfChanged() }
    }

    /// Save both fields now (`saveIfChanged`).
    private func saveDetailsIfChanged() async {
        let current: (displayName: String, signature: String) = (displayName, signature)
        guard current != saved else {
            return
        }
        let field: SaveFailure = current.displayName != saved.displayName ? .displayName : .signature
        if await save(accountID, current.displayName, current.signature) {
            saved = current
            labelPrompt = AccountEditor.prompt(displayName: current.displayName, email: email)
            if saveFailure != .label {
                saveFailure = nil
            }
        } else {
            saveFailure = field
        }
    }
}
