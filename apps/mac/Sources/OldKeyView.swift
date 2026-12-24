import RemoteKit
import SwiftUI

/// A key of an older version can't be used, or stopped this Mac the last time. Goes together with OldFiles.swift.
struct OldKeyView: View {
    let error: OldFileError
    let goOn: (AppModel.Way) -> Void
    @State private var asksToStartOver = false
    @State private var asksToTry = false
    var body: some View {
        InsteadOfTheApp(title: "Tiptop can’t use its old key", text: error.localizedDescription) {
            if error != .unusable { Button("Try once more…") { asksToTry = true }.buttonStyle(MainButton()) }
            if error != .unusable { startOver.buttonStyle(QuietButton()) } else { startOver.buttonStyle(MainButton()) }
            Button("Quit") { NSApp.terminate(nil) }.buttonStyle(QuietButton())
        }
        .confirmationDialog("Try this key once more?", isPresented: $asksToTry, titleVisibility: .visible) {
            Button("Try once more") { goOn(.oldKeyOnceMore) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This Mac could restart without warning. Save your work in other apps first.") }
        .confirmationDialog("Set up Tiptop again?", isPresented: $asksToStartOver, titleVisibility: .visible) {
            Button("Set up again", role: .destructive) {
                Task { if await ThisDevice.ownerIsHere("remove Tiptop’s old keys and set it up again") { goOn(.newKeys) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your devices, sign-in and PIN are removed from Tiptop on this Mac, and your other devices will see it as a new one. To sign in, you may need another of your devices or your recovery code. Your files stay.")
        }
    }
    private var startOver: some View { Button("Set up again…") { asksToStartOver = true } }
}
