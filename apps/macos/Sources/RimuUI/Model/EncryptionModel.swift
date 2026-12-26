import Foundation
import Observation
import RimuCore

/// The fields of the Import PGP key dialog (Figma "Settings · Import PGP
/// key, passphrase"), open while a chosen key file waits for its passphrase.
public struct PgpImportForm: Equatable, Sendable {
    /// Identifies this opening of the dialog.
    let id: UUID = UUID()
    /// The account the key is for.
    public let accountID: Int64
    /// The chosen file's bytes.
    public let bytes: Data
    /// The passphrase as typed.
    public var passphrase: String

    /// Whether Import is enabled: something was typed.
    public var canImport: Bool { !passphrase.isEmpty }
}

/// The file panels of the Encryption block, injected so tests need no UI.
public struct KeyPanels {
    /// Ask for a key file to import; `nil` when cancelled.
    public let chooseFile: @MainActor () async -> URL?
    /// Ask where to save a public key, suggesting a file name; `nil` when cancelled.
    public let chooseSaveLocation: @MainActor (String) async -> URL?

    /// Create panels.
    ///
    /// - Parameters:
    ///   - chooseFile: The open panel.
    ///   - chooseSaveLocation: The save panel.
    public init(
        chooseFile: @escaping @MainActor () async -> URL?,
        chooseSaveLocation: @escaping @MainActor (String) async -> URL?
    ) {
        self.chooseFile = chooseFile
        self.chooseSaveLocation = chooseSaveLocation
    }
}

/// What the app knows about the user's own keys and certificates and the
/// choice to search encrypted mail (Settings › Accounts › Encryption,
/// Settings › General).
@MainActor
@Observable
public final class EncryptionModel {
    /// The OpenPGP key of each account that has one, by account id (two
    /// accounts whose addresses differ only in case, or in how an
    /// accented letter is typed, are one key as text and two accounts).
    public internal(set) var keys: [Int64: PgpKeyInfo] = [:]
    /// The S/MIME certificate of each account the Keychain has one for, by account id.
    public internal(set) var certificates: [Int64: OwnSmimeCertificate] = [:]
    /// Whether what is inside encrypted mail is listed and searched.
    public internal(set) var searchesEncryptedMail: Bool = false
    /// How each account that signs its outgoing mail does it, by account
    /// id; an account that is not here signs nothing.
    public internal(set) var signing: [Int64: OutgoingSigning] = [:]
    /// Whether the user was sent to Keychain Access for a certificate: the
    /// Keychain is read again when they come back.
    var awaitsCertificate: Bool = false
    /// The Import PGP key dialog's fields, while it is open.
    public var importForm: PgpImportForm?
    /// The account whose key the Remove dialog asks about, while it is open.
    public internal(set) var removalCandidate: Int64?

    /// Create the model (no keys, the search choice off).
    public init() {}
}

/// The words of the Encryption block's rows.
public enum EncryptionText {
    /// The caption of the "PGP key" row.
    ///
    /// - Parameter key: The account's key, if it has one.
    /// - Returns: The key id in groups of four, or "None".
    public static func keyCaption(_ key: PgpKeyInfo?) -> String {
        key.map { SigningNote.grouped($0.keyId) } ?? "None"
    }

    /// The caption of the "S/MIME certificate" row.
    ///
    /// - Parameters:
    ///   - certificate: The account's certificate, if the Keychain has one.
    ///   - day: Writes a date (Unix seconds) as a day ("3 Mar 2027").
    /// - Returns: "Sectigo · until 3 Mar 2027", "until 3 Mar 2027" without an issuer, or "None in Keychain".
    public static func certificateCaption(
        _ certificate: OwnSmimeCertificate?, day: (Int64) -> String = SigningNote.day
    ) -> String {
        guard let certificate else {
            return "None in Keychain"
        }
        let until: String = "until \(day(certificate.notAfter))"
        return certificate.issuer.isEmpty ? until : "\(certificate.issuer) · \(until)"
    }

    /// The file name suggested for an exported public key.
    ///
    /// - Parameter email: The account's address.
    /// - Returns: "<address>.asc".
    public static func exportName(for email: String) -> String {
        "\(email).asc"
    }
}
