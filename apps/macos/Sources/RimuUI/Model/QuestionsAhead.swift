import Foundation
import Observation

/// The questions and pickers that were asked for and are not on screen yet,
/// as something is counted or read for them first. The keys from then on are
/// meant for them, not for the mail behind.
@MainActor
@Observable
final class QuestionsAhead {
    /// The window of each.
    private var windows: [UUID: MailWindow] = [:]

    /// The question the current task was started for with its click
    /// (`AppModel.startAsking`): what counts for it ends that one.
    @TaskLocal static var asked: UUID?

    /// Note that a question is on its way, or go on with the one the
    /// current task was started for.
    ///
    /// - Parameter window: The window it comes up in.
    /// - Returns: What `end` takes; it is over already when the window was closed since that click.
    func begin(in window: MailWindow) -> UUID {
        if let asked = Self.asked {
            return asked
        }
        let id: UUID = UUID()
        windows[id] = window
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
    /// - Parameter window: The window.
    func drop(in window: MailWindow) {
        windows = windows.filter { $0.value != window }
    }

    /// Whether one is on its way.
    ///
    /// - Parameter window: The window.
    /// - Returns: `true` while the keys of that window are meant for it.
    func areExpected(in window: MailWindow) -> Bool {
        windows.values.contains(window)
    }
}

extension AppModel {
    /// Do something that ends with a question or a picker on screen, chosen
    /// in a menu, the palette or with a button: from now until it is there,
    /// or nothing is asked, shortcuts of the main window act on nothing.
    /// Nothing is done while another question is there or on its way.
    ///
    /// - Parameter work: What to do, given the main window as it is open now.
    /// - Returns: The task.
    @discardableResult
    func startAsking(_ work: @escaping @MainActor (MailWindow) async -> Void) -> Task<Void, Never> {
        guard acceptsClick(in: mainWindow) else {
            return Task {}
        }
        let window: MailWindow = mainWindow
        let question: UUID = questions.begin(in: window)
        return Task { await ask(question) { await work(window) } }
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
    /// - Parameter window: The window.
    /// - Returns: `true` when a shortcut there must act on nothing.
    func isAboutToBeCovered(_ window: MailWindow) -> Bool {
        questions.areExpected(in: window) || editors.areExpected(from: .mail(window))
    }

    /// Whether a message window's shortcuts are off: while its confirmation
    /// or a message's "More" menu is open, recipients of a reply are dragged, or something is about to come in front of it.
    ///
    /// - Parameter window: The window.
    /// - Returns: `true` when its keys act on nothing.
    func suspendsShortcuts(in window: MailWindow) -> Bool {
        deletionRequest(in: window) != nil || hasMessageMenu(in: window) || isDraggingRecipients
            || isAboutToBeCovered(window)
    }

    /// Whether a message's "More" menu is open in a message window.
    ///
    /// - Parameter window: The window.
    /// - Returns: `false` for the main window, whose menus are `WindowOverlay`s.
    func hasMessageMenu(in window: MailWindow) -> Bool {
        switch window {
        case .main:
            return false
        case .message(let id):
            return messageWindows.window(for: id)?.reader.messageMenu != nil
        }
    }
}
