import AppKit
import CryptoKit

// make update-key: makes the key that signs updates, once. Its private half only goes over the clipboard into the owner's password manager:
// never into the login keychain, where other programs of the same user could get at it, nor into a file or this window.
// With "public" it reads a private half from its input and shows the public one.

typealias Key = Curve25519.Signing.PrivateKey
func key(_ text: String?) -> Key? {
    (text?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { Data(base64Encoded: $0) }.flatMap { try? Key(rawRepresentation: $0) }
}
func publicHalf(_ key: Key) -> String { key.publicKey.rawRepresentation.base64EncodedString() }
func stop(_ why: String) -> Never { FileHandle.standardError.write(Data((why + "\n").utf8)); exit(1) }

if CommandLine.arguments.dropFirst().first == "public" {
    guard let key = key(readLine()) else { stop("That isn't an update key.") }
    print(publicHalf(key))
    exit(0)
}

guard isatty(STDIN_FILENO) == 1 else { stop("Run this in a terminal: it asks you to save the key.") }
let clipboard = NSPasteboard.general, new = Key()
func empty() { clipboard.clearContents() }
print("Close any computer that is open in Tiptop first, because the clipboard goes along. Then press Return.")
guard readLine() != nil else { exit(1) }
// Not to the owner's other devices, and clipboard managers are asked to leave it out.
clipboard.prepareForNewContents(with: .currentHostOnly)
clipboard.setString(new.rawRepresentation.base64EncodedString(), forType: .string)
for mark in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"] { clipboard.setString("", forType: .init(mark)) }
print("The key is on the clipboard. Save it in your password manager as \"Tiptop update key\". Then press Return.")
guard readLine() != nil else { empty(); exit(1) }
empty()
while true {
    print("The clipboard is empty again. Now copy the key from the password manager, to see that it was saved. Then press Return.")
    guard readLine() != nil else { empty(); exit(1) }
    let saved = key(clipboard.string(forType: .string))
    empty()
    if let saved, publicHalf(saved) == publicHalf(new) { break }
    print("That isn't the key.")
}
print("Saved. The public half, for TIPTOP_UPDATE_KEY in apps/mac/Config/App.xcconfig:\n\n\(publicHalf(new))\n")
