import Foundation
import RimuCore

/// The reader's invitation card: answering (Accept, Maybe, Decline, also
/// from the "Change" menu), taking an answer back, and "Add to Calendar".
/// The core reads the invitation and writes the reply from the stored
/// message; the app only names the message and the answer.
extension AppModel {
    /// Answer a message's invitation: the core queues the reply to the
    /// organizer through the Outbox with the undo-send delay and stores
    /// the answer; the bar says "Accepted, reply to <organizer> queued"
    /// (and so on) with Undo while the delay runs, and the card is read again.
    /// A failure changes nothing and shows "Reply failed: …".
    ///
    /// - Parameters:
    ///   - answer: The answer.
    ///   - row: The message carrying the invitation.
    ///   - reader: The reader showing it, whose Change menu closes.
    public func answerInvite(_ answer: InviteAnswer, for row: MessageRow, in reader: ReaderModel) async {
        reader.closeInviteMenu()
        let messageID: UInt64 = row.id
        guard invites.card(for: messageID) != nil, !invites.answering.contains(messageID) else {
            return
        }
        let service: MailService = self.service
        let undoSeconds: Int = general.undoSendSeconds
        invites.answering.insert(messageID)
        defer { invites.answering.remove(messageID) }
        let reply: InviteReply
        do {
            reply = try await Background.run {
                try service.answerInvite(messageID: messageID, answer: answer, undoSeconds: UInt32(max(0, undoSeconds)))
            }
        } catch {
            notice = "\(InviteText.replyFailure) failed: \(ErrorText.describe(error))"
            return
        }
        let label: String = InviteText.toast(answer, organizer: reply.organizerName)
        let accountID: Int64? = row.mailboxId.flatMap { sidebar.account(owning: $0)?.id }
        if undoSeconds > 0 {
            undo.present(
                UndoOffer(
                    kind: .inviteAnswer(outboxID: reply.outboxID, messageID: messageID, previous: reply.previous),
                    label: label, accountID: accountID),
                lifetime: .seconds(undoSeconds))
        } else {
            undo.announce(UndoOffer(kind: .done, label: label))
        }
        if let accountID {
            delivery.schedule(
                .send(outboxID: reply.outboxID, accountID: accountID),
                after: DeliveryCoordinator.sendDelay(undoSeconds: undoSeconds))
        } else {
            deliverAll()
        }
        runningTurn?.arrive()
        await invites.loadCard(for: messageID, reload: true)
        await outbox.refresh()
    }

    /// Carry out `answerInvite` from a click: Undo given from now on is about the answer.
    ///
    /// - Parameters:
    ///   - answer: The answer.
    ///   - row: The invitation's message.
    ///   - reader: The reader that shows it.
    /// - Returns: The task.
    @discardableResult
    func startAnswering(_ answer: InviteAnswer, for row: MessageRow, in reader: ReaderModel) -> Task<Void, Never> {
        guard acceptsClick(in: reader) else {
            return Task {}
        }
        return startChanging(.flags) { await self.answerInvite(answer, for: row, in: reader) }
    }

    /// Show what became of undoing an answer. The core took the reply out of
    /// the Outbox and put back the answer stored before it, both or neither
    /// (`askToTakeBack`); the card is read again, so its buttons come back.
    /// Too late, and the notice says so; then, and after a failure, the
    /// answer stays and its reply goes out.
    ///
    /// - Parameters:
    ///   - messageID: The message carrying the invitation.
    ///   - answer: What the core said.
    /// - Returns: Whether it was taken back; a notice says why not.
    func showInviteAnswerUndone(messageID: UInt64, answer: TimedUndoAnswer) async -> Bool {
        let isCancelled: Bool = tellWhetherCancelled(answer)
        await outbox.refresh()
        if let error = await invites.loadCard(for: messageID, reload: true), isCancelled {
            // The card still says that it was answered.
            notice = ErrorText.describe(error)
            return false
        }
        return isCancelled
    }

    /// "Add to Calendar": write the message's invitation to a new
    /// `<title>.ics` in a fresh temporary folder and open it with the
    /// Mac's app for calendar files (`openFile`). A message the core finds
    /// no invitation in does nothing; a failure shows "Add to Calendar failed: …".
    ///
    /// - Parameter messageID: The message carrying the invitation.
    public func addInviteToCalendar(messageID: UInt64) async {
        let service: MailService = self.service
        let name: String = InviteText.fileName(title: invites.card(for: messageID)?.title ?? "")
        do {
            let file: URL? = try await Background.run { () throws -> URL? in
                guard let data = try service.inviteICS(messageID: messageID) else {
                    return nil
                }
                return try Self.writeInviteFile(data, named: name)
            }
            if let file {
                openFile(file)
            }
        } catch {
            notice = "\(InviteText.addFailure) failed: \(ErrorText.describe(error))"
        }
    }

    /// Write calendar bytes to a new file in a fresh temporary folder. It
    /// stays when the app quits, since the calendar may not have read it
    /// yet, and goes at the next launch.
    ///
    /// - Parameters:
    ///   - data: The iCalendar bytes.
    ///   - name: The file name ("Q1 roadmap review.ics").
    /// - Returns: The file's URL.
    /// - Throws: A file system error.
    nonisolated static func writeInviteFile(_ data: Data, named name: String) throws -> URL {
        let folder: URL = TemporaryFolders.new(.invite, in: FileManager.default.temporaryDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file: URL = folder.appendingPathComponent(name, isDirectory: false)
        try data.write(to: file, options: .withoutOverwriting)
        return file
    }
}
