import RemoteKit
import SwiftUI

/// What the lock looks like. When it shows, and what opens it, is decided in `AppLock` and `LockKeeper`.
struct LockPage: View {
    let page: AppLock.Page
    let canUsePIN: Bool, pinIsUsedUp: Bool
    let unlock: () -> Void
    let usePIN: () -> Void
    let typed: (String) -> Void
    @AppStorage("appearance") private var appearance = "auto"
    @Environment(\.verticalSizeClass) private var room

    var body: some View {
        ZStack {
            Backdrop()
            switch page {
            case .pin(let question): pin(question)
            case .impossible:
                InsteadOfTheApp(title: "Tiptop can’t start", text: "This \(ThisDevice.name) has no passcode. Set one in the Settings app, then try again.") {
                    Button("Try again", action: unlock).buttonStyle(MainButton())
                }
            case .open, .covered, .asking, .choices:
                GeometryReader { space in
                    mark(128).position(x: space.size.width / 2, y: space.size.height * 0.46)
                    if page == .choices {
                        VStack(spacing: 4) {
                            Button("Unlock", action: unlock).buttonStyle(MainButton()).keyboardShortcut(.defaultAction)
                            if canUsePIN { Button("Use PIN", action: usePIN).buttonStyle(LinkButton()) }
                            else if pinIsUsedUp {
                                Text("Too many tries. Use \(Self.otherWays).").font(.system(size: Theme.small)).foregroundStyle(Theme.accent)
                                    .multilineTextAlignment(.center).padding(.horizontal, 28).padding(.top, 10)
                            }
                        }
                        .frame(maxWidth: .infinity).offset(y: space.size.height * 0.635)
                    }
                }
                .ignoresSafeArea()
            }
        }
        .foregroundStyle(Theme.text).font(.system(size: Theme.body))
        .preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
    }

    private static var otherWays: String { Biometric.name == "your passcode" ? "your passcode" : "\(Biometric.name) or your passcode" }

    private func pin(_ question: PINQuestion) -> some View {
        // On a phone that lies on its side the keys need all the height.
        let layout = room == .compact ? AnyLayout(HStackLayout(spacing: 72)) : AnyLayout(VStackLayout(spacing: 60))
        return layout {
            mark(96)
            VStack(spacing: 6) {
                Text(question.title).fontWeight(.semibold).padding(.bottom, 10)
                PINField(label: "Your PIN", done: typed)
                Button("Use \(Biometric.name)", action: unlock).buttonStyle(LinkButton()).padding(.top, 4)
            }
        }
    }

    /// `width` is that of the icon itself. Its picture has room around it for the shadow.
    private func mark(_ width: CGFloat) -> some View {
        Image("Mark").resizable().interpolation(.high).aspectRatio(contentMode: .fit).frame(width: width * 344 / 285).accessibilityLabel("Tiptop Remote")
    }
}
