// Update signing, used by the maintainer and the release workflow.
//
//   swift scripts/update_key.swift new <private-key-file>   create a key; prints the public half
//   swift scripts/update_key.swift sign <file>              sign with WISP_UPDATE_KEY; prints the signature.
//       Refuses a key that does not match update/public-key.txt, which installed apps trust.
import Foundation
import CryptoKit

func fail(_ message: String) -> Never { fputs(message + "\n", stderr); exit(1) }

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count == 2 else { fail("usage: update_key.swift new <private-key-file> | sign <file>") }

switch arguments[0] {
case "new":
    let path = arguments[1]
    guard !FileManager.default.fileExists(atPath: path) else { fail("\(path) already exists. Not overwriting a key.") }
    let key = Curve25519.Signing.PrivateKey()
    guard FileManager.default.createFile(atPath: path, contents: Data(key.rawRepresentation.base64EncodedString().utf8),
                                         attributes: [.posixPermissions: 0o600]) else { fail("Could not write \(path)") }
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "sign":
    guard let text = ProcessInfo.processInfo.environment["WISP_UPDATE_KEY"],
          let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { fail("WISP_UPDATE_KEY is missing or not a key") }
    let trusted = (try? String(contentsOfFile: "update/public-key.txt", encoding: .utf8))?
        .trimmingCharacters(in: .whitespacesAndNewlines)
    if let trusted = trusted, trusted != key.publicKey.rawRepresentation.base64EncodedString() {
        fail("WISP_UPDATE_KEY does not match update/public-key.txt")
    }
    guard let data = FileManager.default.contents(atPath: arguments[1]),
          let signature = try? key.signature(for: data) else { fail("Could not sign \(arguments[1])") }
    print(signature.base64EncodedString())
default:
    fail("unknown command")
}
