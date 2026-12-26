import Foundation

/// Makes saves one after the other, in the order they were asked for.
@MainActor
final class SaveQueue {
    /// The last save asked for; the next one waits for it.
    private var last: Task<Void, Never>?
    /// How many saves are under way or waiting.
    private var count: Int = 0

    /// Whether no save is under way or waiting.
    var isEmpty: Bool {
        count == 0
    }

    /// Make a save once the ones asked for before it are over, and wait for it.
    ///
    /// - Parameter save: Makes it; it reads what to save when its turn comes.
    func inTurn(_ save: @escaping @MainActor () async -> Void) async {
        let earlier: Task<Void, Never>? = last
        count += 1
        let turn: Task<Void, Never> = Task {
            await earlier?.value
            await save()
            count -= 1
        }
        last = turn
        await turn.value
    }
}
