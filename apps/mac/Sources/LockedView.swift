import RemoteKit
import SwiftUI

/// Tiptop's saved data can't be trusted. Only the owner gets further, and nothing goes without a clear yes.
struct LockedView: View {
    let startOver: () -> Void
    @State private var asks = false
    var body: some View {
        InsteadOfTheApp(title: "Tiptop is locked", text: ListError.refused.localizedDescription) {
            Button("Set up again…") { asks = true }.buttonStyle(MainButton())
            Button("Quit") { NSApp.terminate(nil) }.buttonStyle(QuietButton())
        }
        .confirmationDialog("Set up Tiptop again?", isPresented: $asks, titleVisibility: .visible) {
            Button("Set up again", role: .destructive) {
                Task { if await ThisDevice.ownerIsHere("set up Tiptop again and remove what it can’t trust") { startOver() } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your devices, sign-in and PIN may be removed from Tiptop on this Mac. You can add them again. To sign in, you may need another of your devices or your recovery code. Your files stay.")
        }
    }
}
