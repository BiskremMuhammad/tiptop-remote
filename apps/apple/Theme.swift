import SwiftUI

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, opacity: opacity)
    }
    fileprivate init(_ light: Color, _ dark: Color) {
        #if os(macOS)
        self.init(nsColor: NSColor(name: nil) { NSColor($0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light) })
        #else
        self.init(uiColor: UIColor { UIColor($0.userInterfaceStyle == .dark ? dark : light) })
        #endif
    }
}

/// Deep, warm and quiet. Taken from the approved design.
enum Theme {
    static let base = Color(Color(hex: 0xEFEAE4), Color(hex: 0x171210))
    static let glow = Color(Color(hex: 0xF8F5F1), Color(hex: 0x241C18))
    static let text = Color(Color(hex: 0x241D19), Color(hex: 0xF5EEE7))
    static let soft = Color(Color(hex: 0x756A62), Color(hex: 0xAB9D92))
    static let line = Color(Color(hex: 0x3C281C, opacity: 0.1), Color(hex: 0xFFEBDC, opacity: 0.09))
    static let fill = Color(Color(hex: 0x463022, opacity: 0.07), Color(hex: 0xFFEBDC, opacity: 0.08))
    static let button = Color(Color(hex: 0x2A211C), Color(hex: 0xF3E9DF))
    static let buttonText = Color(Color(hex: 0xFBF7F2), Color(hex: 0x231A15))
    static let panel = Color(Color(hex: 0xFBF9F6), Color(hex: 0x2A211D))
    /// The chosen one in a group, also on top of a panel.
    static let raised = Color(Color(hex: 0xFFFFFF), Color(hex: 0x4A3D36))
    static let shadow = Color(Color(hex: 0x4A3020, opacity: 0.2), Color(hex: 0x000000, opacity: 0.42))
    static let accent = Color(Color(hex: 0xA4583A), Color(hex: 0xDD9A76))

    #if os(macOS)
    static let body: CGFloat = 15, small: CGFloat = 13, tap: CGFloat = 0, rowHeight: CGFloat = 32, choiceHeight: CGFloat = 30, cardPadding: CGFloat = 32
    #else
    /// iPhone and iPad text is larger, and everything you tap is at least 44 points high.
    static let body: CGFloat = 17, small: CGFloat = 15, tap: CGFloat = 44, rowHeight: CGFloat = 44, choiceHeight: CGFloat = 36, cardPadding: CGFloat = 26
    #endif

    static let settle = Animation.timingCurve(0.3, 0.9, 0.3, 1, duration: 0.6)
    /// From the carousel to the list and back.
    static let glide = Animation.timingCurve(0.3, 0.9, 0.3, 1, duration: 0.5)
    static let dive = Animation.timingCurve(0.65, 0, 0.2, 1, duration: 0.8)
}

struct Backdrop: View {
    var body: some View {
        GeometryReader { space in
            Theme.base.overlay(EllipticalGradient(colors: [Theme.glow, Theme.glow.opacity(0)], center: UnitPoint(x: 0.5, y: 0.38), startRadiusFraction: 0, endRadiusFraction: 0.72))
                .frame(width: space.size.width, height: space.size.height)
        }
        .ignoresSafeArea()
    }
}

struct MainButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: Theme.body, weight: .semibold)).foregroundStyle(Theme.buttonText)
            .padding(.horizontal, 30).frame(minWidth: 132, minHeight: max(44, Theme.tap + 4)).background(Theme.button, in: .capsule)
            .opacity(enabled ? 1 : 0.35).scaleEffect(configuration.isPressed ? 0.97 : 1).animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct LinkButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: Theme.small)).foregroundStyle(Theme.accent).padding(.horizontal, 10).padding(.vertical, 5).frame(minHeight: Theme.tap)
            .contentShape(.rect).opacity(configuration.isPressed ? 0.6 : 1)
    }
}

struct QuietButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Label(configuration: configuration) }
    private struct Label: View {
        let configuration: Configuration
        @State private var over = false
        var body: some View {
            configuration.label.font(.system(size: Theme.small)).foregroundStyle(over ? Theme.text : Theme.soft).padding(.horizontal, 13).frame(height: max(30, Theme.tap))
                .background(over ? Theme.fill : .clear, in: .capsule).contentShape(.capsule).onHover { over = $0 }
        }
    }
}
