import RemoteKit
import SwiftUI

/// Instead of the whole app. Nothing of it runs meanwhile, so nobody can open this device.
struct CannotStart: View {
    let error: Error
    let again: () -> Void
    var body: some View {
        InsteadOfTheApp(title: "Tiptop can’t start", text: error.localizedDescription) {
            Button("Try again", action: again).buttonStyle(MainButton())
        }
    }
}

struct InsteadOfTheApp<Buttons: View>: View {
    let title: String, text: String
    @ViewBuilder let buttons: Buttons
    var body: some View {
        ZStack {
            Backdrop()
            VStack(spacing: 14) {
                Text(title).font(.system(size: Theme.text(28), weight: .semibold)).multilineTextAlignment(Theme.isLarge ? .center : .leading)
                Text(text).foregroundStyle(Theme.soft).multilineTextAlignment(.center).frame(maxWidth: 460)
                VStack(spacing: 4) { buttons }.padding(.top, 8)
            }
            .padding(24).scrollsWhenLarge()
        }
        .foregroundStyle(Theme.text).font(.system(size: Theme.body))
    }
}
