import Foundation

/// Markdown a text box is asked to insert at its cursor.
public struct EditorInsertion: Identifiable, Equatable, Sendable {
    /// Tells this request from another one for the same text.
    public let id: UUID
    /// The text.
    public let text: String
}

/// The insertions a text box has not made yet, in the order asked for. The
/// box makes one per update and names the one it made, so a second image
/// asked for meanwhile does not take the place of the first. One whose
/// text is still being read keeps its place, and those after it wait.
struct EditorInsertions {
    /// An insertion that was asked for.
    private struct Place {
        /// Which one.
        let id: UUID
        /// The text, once it is known.
        var text: String?
    }

    /// The insertions, the next one first.
    private var places: [Place] = []

    /// The one to make now, or `nil`.
    var next: EditorInsertion? {
        places.first.flatMap { place in place.text.map { EditorInsertion(id: place.id, text: $0) } }
    }

    /// Whether every insertion asked for was made.
    var isEmpty: Bool {
        places.isEmpty
    }

    /// Ask for one after those that wait.
    ///
    /// - Parameter text: The Markdown.
    mutating func add(_ text: String) {
        places.append(Place(id: UUID(), text: text))
    }

    /// Ask for one after those that wait, whose text is not known yet.
    ///
    /// - Returns: Its place, for `fill(_:with:)` and `giveUp(_:)`.
    mutating func reserve() -> UUID {
        let id: UUID = UUID()
        places.append(Place(id: id, text: nil))
        return id
    }

    /// The text of a reserved insertion is known.
    ///
    /// - Parameters:
    ///   - id: Its place.
    ///   - text: The Markdown.
    mutating func fill(_ id: UUID, with text: String) {
        guard let index = places.firstIndex(where: { $0.id == id }) else {
            return
        }
        places[index].text = text
    }

    /// A reserved insertion ended: without a text it gives up its place.
    ///
    /// - Parameter id: Its place.
    mutating func giveUp(_ id: UUID) {
        places.removeAll { $0.id == id && $0.text == nil }
    }

    /// The box made one.
    ///
    /// - Parameter id: Which; one that does not wait changes nothing.
    mutating func made(_ id: UUID) {
        places.removeAll { $0.id == id }
    }
}
