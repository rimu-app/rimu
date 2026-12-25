// Check the EdDSA signature of an update archive with a public key, as an
// installed copy of Rimu does before it accepts the update.
//
//   xcrun swift scripts/verify_signature.swift <public key, base64> <signature, base64> <archive>
//
// Exits with 0 when the signature is good, 1 when it is not, 2 on bad input.
import CryptoKit
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 4,
    let keyBytes = Data(base64Encoded: arguments[1]),
    let signature = Data(base64Encoded: arguments[2]),
    let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyBytes),
    let archive = try? Data(contentsOf: URL(fileURLWithPath: arguments[3]), options: .mappedIfSafe)
else {
    FileHandle.standardError.write(Data("usage: verify_signature.swift <public key> <signature> <archive>\n".utf8))
    exit(2)
}
exit(key.isValidSignature(signature, for: archive) ? 0 : 1)
