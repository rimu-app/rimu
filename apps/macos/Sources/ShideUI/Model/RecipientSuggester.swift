import Foundation
import Observation
import ShideCore

/// Recipient autocomplete for one compose window: suggestions for the token
/// being typed in an address field, debounced and fetched off the main thread.
@MainActor
@Observable
public final class RecipientSuggester {
    /// The default delay between typing and asking the core.
    public static let defaultDebounce: Duration = .milliseconds(80)
    /// The most suggestions shown.
    public static let limit: UInt32 = 6

    /// The suggestions, best first; empty when the list is hidden.
    public private(set) var suggestions: [Person] = []
    /// The highlighted suggestion.
    public private(set) var highlighted: Int = 0
    /// The field the suggestions are for.
    public private(set) var field: AddressField?

    /// The mail core.
    @ObservationIgnored private let service: MailService
    /// Delay before asking.
    @ObservationIgnored private let debounce: Duration
    /// The pending request; exposed so tests can await it.
    @ObservationIgnored public private(set) var task: Task<Void, Never>?

    /// Create a suggester.
    ///
    /// - Parameters:
    ///   - service: The mail core.
    ///   - debounce: Delay before asking.
    public init(service: MailService, debounce: Duration = RecipientSuggester.defaultDebounce) {
        self.service = service
        self.debounce = debounce
    }

    /// Whether the list is showing.
    public var isShowing: Bool {
        !suggestions.isEmpty
    }

    /// The highlighted person, if the list is showing.
    public var selected: Person? {
        suggestions.indices.contains(highlighted) ? suggestions[highlighted] : nil
    }

    /// Ask for suggestions for a token after the debounce; an empty token hides the list.
    ///
    /// - Parameters:
    ///   - field: The field being typed in.
    ///   - token: The token under the cursor.
    ///   - exclude: Addresses already in the draft (lowercased), left out.
    public func update(field: AddressField, token: String, exclude: Set<String>) {
        task?.cancel()
        let typed: String = token.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else {
            dismiss()
            return
        }
        let service: MailService = self.service
        let delay: Duration = debounce
        let limit: UInt32 = Self.limit
        task = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            let people: [Person] = (try? await Background.run {
                try service.suggestRecipients(typed: typed, limit: limit)
            }) ?? []
            guard !Task.isCancelled, let self else {
                return
            }
            self.field = field
            self.suggestions = people.filter { !$0.email.isEmpty && !exclude.contains($0.email.lowercased()) }
            self.highlighted = 0
        }
    }

    /// Move the highlight, wrapping around.
    ///
    /// - Parameter delta: Steps; positive moves down.
    public func move(by delta: Int) {
        guard !suggestions.isEmpty else {
            return
        }
        highlighted = ((highlighted + delta) % suggestions.count + suggestions.count) % suggestions.count
    }

    /// Highlight a suggestion (pointer hover).
    ///
    /// - Parameter index: Its position.
    public func highlight(_ index: Int) {
        if suggestions.indices.contains(index) {
            highlighted = index
        }
    }

    /// Hide the list and cancel a pending request.
    public func dismiss() {
        task?.cancel()
        suggestions = []
        highlighted = 0
        field = nil
    }
}
