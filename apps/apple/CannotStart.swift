import RemoteKit
import SwiftUI

/// Instead of the whole app. Nothing of it runs meanwhile, so nobody can open this device.
struct CannotStart: View {
    let error: Error
    var button = "Try again"
    let again: () -> Void
    var body: some View {
        ZStack {
            Backdrop()
            VStack(spacing: 14) {
                Text("Tiptop can’t start").font(.system(size: 28, weight: .semibold))
                Text(error.localizedDescription).foregroundStyle(Theme.soft).multilineTextAlignment(.center).frame(maxWidth: 460)
                Button(button, action: again).buttonStyle(MainButton()).padding(.top, 8)
            }
            .padding(24)
        }
        .foregroundStyle(Theme.text).font(.system(size: Theme.body))
    }
}
