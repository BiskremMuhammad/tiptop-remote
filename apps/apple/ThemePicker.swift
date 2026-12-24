import SwiftUI

/// Auto, light or dark, each with its icon.
struct ThemePicker: View {
    @AppStorage("appearance") private var appearance = "auto"
    private let ways = [("auto", "Auto", "circle.lefthalf.filled"), ("light", "Light", "sun.max.fill"), ("dark", "Dark", "moon.stars.fill")]

    var body: some View {
        HStack(spacing: 10) {
            ForEach(ways, id: \.0) { id, name, icon in
                let on = appearance == id
                Button { withAnimation(.easeOut(duration: 0.25)) { appearance = id } } label: {
                    VStack(spacing: 8) {
                        Image(systemName: icon).font(.system(size: 22)).foregroundStyle(on ? Theme.accent : Theme.soft).frame(height: 26).symbolEffect(.bounce, value: on)
                        Text(name).font(.system(size: Theme.small, weight: on ? .semibold : .regular)).foregroundStyle(on ? Theme.text : Theme.soft)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 14).background(on ? Theme.raised : Theme.fill, in: .rect(cornerRadius: 14))
                    .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.accent, lineWidth: on ? 1.5 : 0) }.contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityLabel(name).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(.vertical, 16)
        .accessibilityElement(children: .contain).accessibilityLabel("Theme")
    }
}

/// On the home screen: from light to dark and back in one click.
struct ThemeSwitch: View {
    @AppStorage("appearance") private var appearance = "auto"
    @Environment(\.colorScheme) private var scheme
    private var dark: Bool { scheme == .dark }

    var body: some View {
        Button { appearance = dark ? "light" : "dark" } label: {
            Image(systemName: dark ? "sun.max.fill" : "moon.fill").font(.system(size: Theme.small + 1)).contentTransition(.symbolEffect(.replace)).frame(width: 18)
        }
        .animation(.easeOut(duration: 0.25), value: dark)
        .help(dark ? "Light theme" : "Dark theme").accessibilityLabel(dark ? "Switch to light theme" : "Switch to dark theme")
    }
}
