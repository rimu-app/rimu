import Foundation
import Observation

/// The senders whose remote content always loads, for Settings › Remote
/// content, read from the core (`remoteSenders`).
@MainActor
@Observable
public final class RemoteSendersModel {
    /// The senders' lower-cased addresses, sorted.
    public private(set) var addresses: [String] = []

    /// The mail core.
    @ObservationIgnored private let service: MailService

    /// Create the model.
    ///
    /// - Parameter service: The mail core.
    public init(service: MailService) {
        self.service = service
    }

    /// Read the list off the main thread; a failure keeps the old list.
    public func load() async {
        let service: MailService = self.service
        if let loaded = try? await Background.run({ try service.remoteSenders() }) {
            addresses = loaded
        }
    }
}
