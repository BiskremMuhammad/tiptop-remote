import SwiftUI

/// Apple's and Google's own colours and logos, as their rules ask.
struct SignInButton: View {
    enum Way { case apple, google, test }
    let way: Way
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    private var dark: Bool { scheme == .dark }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                switch way {
                // The apple has air below it in the font; this puts it in line with the words.
                case .apple: Image(systemName: "apple.logo").font(.system(size: 19)).offset(y: -1)
                case .google: Image("Google").resizable().frame(width: 18, height: 18)
                case .test: Image(systemName: "hammer").font(.system(size: 15))
                }
                Text(title)
            }
            .font(.system(size: Theme.body, weight: .medium)).frame(maxWidth: 300, minHeight: 48)
            .foregroundStyle(text).background(fill, in: .capsule).overlay { Capsule().strokeBorder(line) }.contentShape(.capsule)
        }
        .buttonStyle(Press())
    }

    private var title: String { switch way { case .apple: "Continue with Apple"; case .google: "Continue with Google"; case .test: "Continue with a test account" } }
    private var fill: Color {
        switch way { case .apple: dark ? .white : .black; case .google: Color(hex: dark ? 0x131314 : 0xFFFFFF); case .test: Theme.fill }
    }
    private var text: Color {
        switch way { case .apple: dark ? .black : .white; case .google: Color(hex: dark ? 0xE3E3E3 : 0x1F1F1F); case .test: Theme.text }
    }
    private var line: Color { way == .google ? Color(hex: dark ? 0x8E918F : 0x747775) : .clear }

    private struct Press: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(configuration.isPressed ? 0.8 : 1).scaleEffect(configuration.isPressed ? 0.98 : 1).animation(.easeOut(duration: 0.15), value: configuration.isPressed)
        }
    }
}
