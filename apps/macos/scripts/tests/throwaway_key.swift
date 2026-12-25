// Make a throwaway EdDSA key and sign with it, for the release tests only.
// It never reads the Keychain.
//
//   xcrun swift throwaway_key.swift make                 prints "<seed> <public key>", both base64
//   xcrun swift throwaway_key.swift sign <seed> <file>   prints the file's signature, base64
import CryptoKit
import Foundation

let arguments = CommandLine.arguments
if arguments.count == 2, arguments[1] == "make" {
    let key = Curve25519.Signing.PrivateKey()
    print(key.rawRepresentation.base64EncodedString(), key.publicKey.rawRepresentation.base64EncodedString())
} else if arguments.count == 4, arguments[1] == "sign", let seed = Data(base64Encoded: arguments[2]) {
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
    let file = try Data(contentsOf: URL(fileURLWithPath: arguments[3]))
    print(try key.signature(for: file).base64EncodedString())
} else {
    exit(2)
}
