import Foundation
import Observation

/// The editable details of one account in Settings: the display name saves
/// when committed (Return or leaving the field), the signature a moment after
/// the last edit or when committed. Saving goes through `save`, which updates
/// the core and reloads the account lists.
@MainActor
@Observable
public final class AccountEditor {
    /// The account.
    public let accountID: Int64
    /// The address, shown read-only.
    public let email: String
    /// The display name being edited.
    public var displayName: String
    /// The signature (Markdown) being edited.
    public private(set) var signature: String
    /// The pending debounced signature save; exposed so tests can await it.
    @ObservationIgnored public private(set) var pendingSave: Task<Void, Never>?

    /// The last saved display name and signature.
    @ObservationIgnored private var saved: (displayName: String, signature: String)
    /// Wait after the last signature edit before saving.
    @ObservationIgnored private let signatureDebounce: Duration
    /// Saves (account, display name, signature).
    @ObservationIgnored private let save: @MainActor (Int64, String, String) async -> Void

    /// Create an editor.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - email: Its address.
    ///   - displayName: Its display name.
    ///   - signature: Its signature.
    ///   - signatureDebounce: Wait after the last signature edit before saving.
    ///   - save: Saves the details.
    public init(
        accountID: Int64, email: String, displayName: String, signature: String, signatureDebounce: Duration,
        save: @escaping @MainActor (Int64, String, String) async -> Void
    ) {
        self.accountID = accountID
        self.email = email
        self.displayName = displayName
        self.signature = signature
        self.saved = (displayName, signature)
        self.signatureDebounce = signatureDebounce
        self.save = save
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

    /// Save both fields when either differs from what was last saved.
    private func saveIfChanged() async {
        let current: (displayName: String, signature: String) = (displayName, signature)
        guard current != saved else {
            return
        }
        saved = current
        await save(accountID, current.displayName, current.signature)
    }
}
