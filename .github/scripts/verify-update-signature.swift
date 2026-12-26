// Checks that a file's EdDSA signature matches the SUPublicEDKey of an app.
// Usage: swift verify-update-signature.swift <file> <signature> <app>
import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("::error::\(message)\n".utf8))
    exit(1)
}

let arguments = CommandLine.arguments
guard arguments.count == 4 else { fail("Usage: verify-update-signature.swift <file> <signature> <app>") }

let info = URL(filePath: arguments[3]).appending(path: "Contents/Info.plist")
guard let data = try? Data(contentsOf: info),
      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
      let encodedKey = plist["SUPublicEDKey"] as? String else { fail("The app has no SUPublicEDKey.") }
guard let rawKey = Data(base64Encoded: encodedKey), rawKey.count == 32,
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: rawKey) else {
    fail("SUPublicEDKey isn't an Ed25519 public key: \(encodedKey)")
}
guard let signature = Data(base64Encoded: arguments[2]), signature.count == 64 else {
    fail("The signature isn't an Ed25519 signature.")
}
guard let file = try? Data(contentsOf: URL(filePath: arguments[1]), options: .mappedIfSafe) else {
    fail("Couldn't read \(arguments[1]).")
}
guard key.isValidSignature(signature, for: file) else {
    fail("The signature doesn't match the file and the app's SUPublicEDKey.")
}
print("The signature matches the file and the app's SUPublicEDKey.")
