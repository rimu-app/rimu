import Foundation
import Observation

/// The questions and pickers that were asked for and are not on screen yet,
/// as something is counted or read for them first. The keys from then on are
/// meant for them, not for the mail behind.
@MainActor
@Observable
final class QuestionsAhead {
    /// The window of each: a message window's id, `nil` for the main window.
    private var windows: [UUID: UUID?] = [:]

    /// The question the current task was started for with its click
    /// (`AppModel.startAsking`): what counts for it ends that one.
    @TaskLocal static var asked: UUID?

    /// Note that a question is on its way, or go on with the one the
    /// current task was started for.
    ///
    /// - Parameter window: The message window it comes up in; `nil` for the main window.
    /// - Returns: What `end` takes.
    func begin(in window: UUID?) -> UUID {
        if let asked = Self.asked, windows[asked] != nil {
            return asked
        }
        let id: UUID = UUID()
        windows[id] = .some(window)
        return id
    }

    /// Note that a question is on screen, or does not come: it could not be
    /// counted for, or there is nothing to ask.
    ///
    /// - Parameter id: What `begin` returned.
    /// - Returns: `false` when its window closed meanwhile, or it was ended before: nothing is to be asked.
    @discardableResult
    func end(_ id: UUID) -> Bool {
        windows.removeValue(forKey: id) != nil
    }

    /// A window closed: what was to be asked in it does not come.
    ///
    /// - Parameter window: The message window; `nil` for the main window.
    func drop(in window: UUID?) {
        windows = windows.filter { $0.value != window }
    }

    /// Whether one is on its way.
    ///
    /// - Parameter window: The message window; `nil` for the main window.
    /// - Returns: `true` while the keys of that window are meant for it.
    func areExpected(in window: UUID?) -> Bool {
        windows.values.contains(window)
    }
}

extension AppModel {
    /// Do something that ends with a question or a picker on screen, chosen
    /// in a menu, the palette or with a button: from now until it is there,
    /// or nothing is asked, shortcuts of the main window act on nothing.
    /// Nothing is done while another question is there or on its way.
    ///
    /// - Parameter work: What to do.
    /// - Returns: The task.
    @discardableResult
    func startAsking(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        guard acceptsClick(inMessageWindow: nil) else {
            return Task {}
        }
        let question: UUID = questions.begin(in: nil)
        return Task { await ask(question, work) }
    }

    /// Do what ends with a question. Its keys are free again when that is on
    /// screen or known not to come, at the latest when the work is done.
    ///
    /// - Parameters:
    ///   - question: What `QuestionsAhead.begin` returned; `nil` for work that asks nothing.
    ///   - work: What to do.
    func ask(_ question: UUID?, _ work: @MainActor () async -> Void) async {
        await QuestionsAhead.$asked.withValue(question) { await work() }
        question.map { _ = questions.end($0) }
    }

    /// Whether the next key belongs to something that is about to be in
    /// front of the window with the keyboard: a question that is counted
    /// for, or an editor that a command opens (`EditorsAhead`).
    ///
    /// - Parameter window: A message window; `nil` for the main window.
    /// - Returns: `true` when a shortcut there must act on nothing.
    func isAboutToBeCovered(_ window: UUID?) -> Bool {
        questions.areExpected(in: window) || editors.areExpected(in: window)
    }

    /// Whether a message window's shortcuts are off: while its confirmation
    /// is open, or something is about to come in front of it.
    ///
    /// - Parameter window: The window.
    /// - Returns: `true` when its keys act on nothing.
    func suspendsShortcuts(inMessageWindow window: UUID) -> Bool {
        deletionRequest(inMessageWindow: window) != nil || isAboutToBeCovered(window)
    }
}
