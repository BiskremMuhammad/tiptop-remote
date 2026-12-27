import RemoteKit
import SwiftUI

/// Apple's and Google's own colours and logos, as their rules ask. Google is always white; Apple is black on light and white on dark, which it asks for.
struct SignInButton: View {
    /// Apple's or Google's own, for a line of text.
    struct Logo: View {
        let way: Way
        /// Google's too in one colour, that of the words beside it.
        var isPlain = false
        var body: some View {
            switch way {
            // The apple has air below it in the font; this puts it in line with the words.
            case .apple: Image(systemName: "apple.logo").font(.system(size: 19)).offset(y: -1)
            case .google: Image("Google").renderingMode(isPlain ? .template : .original).resizable().frame(width: 18, height: 18)
            case .test: Image(systemName: "hammer").font(.system(size: 15))
            }
        }
    }

    enum Way: String { case apple, google, test }
    let way: Way
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    private var dark: Bool { scheme == .dark }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Logo(way: way)
                Text(title).multilineTextAlignment(Theme.isLarge ? .center : .leading)
            }
            .font(.system(size: Theme.body, weight: .medium)).padding(.horizontal, Theme.isLarge ? 20 : 0).padding(.vertical, Theme.isLarge ? 8 : 0).frame(maxWidth: Theme.wayWidth, minHeight: Theme.wayHeight)
            .foregroundStyle(text).background(fill, in: .capsule).overlay { Capsule().strokeBorder(line) }.contentShape(.capsule)
        }
        .buttonStyle(Press())
    }

    private var title: String { switch way { case .apple: "Continue with Apple"; case .google: "Continue with Google"; case .test: "Continue with a test account" } }
    private var fill: Color {
        switch way { case .apple: dark ? .white : .black; case .google: .white; case .test: Theme.fill }
    }
    private var text: Color {
        switch way { case .apple: dark ? .black : .white; case .google: Color(hex: 0x1F1F1F); case .test: Theme.text }
    }
    private var line: Color { way == .google && !dark ? Color(hex: 0x747775) : .clear }

    private struct Press: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(configuration.isPressed ? 0.8 : 1).scaleEffect(configuration.isPressed ? 0.98 : 1).animation(.easeOut(duration: 0.15), value: configuration.isPressed)
        }
    }
}

extension SignInButton.Way {
    /// Those that this copy of the app was built with, in the order of the buttons.
    static var offered: [Self] { [AccountSetup.apple ? .apple : nil, AccountSetup.google != nil ? .google : nil, AccountSetup.test ? .test : nil].compactMap { $0 } }
    @MainActor var provider: AccountService.Provider? {
        switch self {
        case .apple: SignIn.apple()
        case .google: AccountSetup.google.map { SignIn.google(client: $0) }
        case .test: SignIn.test(name: "test@example.com")
        }
    }
}
