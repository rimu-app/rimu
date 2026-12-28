import Foundation
import Observation
import RimuCore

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
    /// Counts the times the list is to show the highlighted row, which may be
    /// scrolled out of sight: whenever something is typed, an answer comes or
    /// an arrow is pressed, also when the row stays the same.
    private(set) var reveals: Int = 0
    /// The field the suggestions are for.
    public private(set) var field: AddressField?
    /// The typed text the suggestions answer. The list stays while the next
    /// request runs, so it can lag behind what is in the field.
    @ObservationIgnored private var answeredToken: String = ""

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

    /// The highlighted person, when a key (Return, Tab, a comma) may take
    /// them for the text in the field now.
    ///
    /// The list can be one or more keystrokes behind the field. A list that
    /// answers other text gives its highlighted person only when that text
    /// is not an address of its own and is part of the person's name or address.
    ///
    /// - Parameter token: The token in the field now.
    /// - Returns: The person, or `nil` when the typed text goes first.
    public func selected(for token: String) -> Person? {
        let typed: String = token.trimmingCharacters(in: .whitespaces)
        guard let person = selected else {
            return nil
        }
        guard typed != answeredToken else {
            return person
        }
        guard !typed.isEmpty, AddressList.address(in: typed) == nil else {
            return nil
        }
        let matches: Bool = [person.email, person.name ?? ""].contains { $0.localizedCaseInsensitiveContains(typed) }
        return matches ? person : nil
    }

    /// Ask for suggestions for a token after the debounce; an empty token hides the list.
    ///
    /// - Parameters:
    ///   - field: The field being typed in.
    ///   - token: The token under the cursor.
    ///   - exclude: Addresses already in the draft, left out.
    public func update(field: AddressField, token: String, exclude: [String]) {
        task?.cancel()
        let typed: String = token.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else {
            dismiss()
            return
        }
        reveals += 1
        let service: MailService = self.service
        let delay: Duration = debounce
        // Those left out must not take the place of others.
        let limit: UInt32 = Self.limit + UInt32(exclude.count)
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
            let others: [Person] = people.filter { person in
                !person.email.isEmpty && !exclude.contains { SenderAddresses.same($0, person.email) }
            }
            self.suggestions = Array(others.prefix(Int(Self.limit)))
            self.highlighted = 0
            self.reveals += 1
            self.answeredToken = typed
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
        reveals += 1
    }

    /// Highlight a suggestion (pointer hover). The list does not scroll to it.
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
        answeredToken = ""
    }
}
