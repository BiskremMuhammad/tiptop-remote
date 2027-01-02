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
    static let soft = Color(Color(hex: 0x695E56), Color(hex: 0xAB9D92))
    static let line = Color(Color(hex: 0x3C281C, opacity: 0.1), Color(hex: 0xFFEBDC, opacity: 0.09))
    static let fill = Color(Color(hex: 0x463022, opacity: 0.07), Color(hex: 0xFFEBDC, opacity: 0.08))
    static let button = Color(Color(hex: 0x2A211C), Color(hex: 0xF3E9DF))
    static let buttonText = Color(Color(hex: 0xFBF7F2), Color(hex: 0x231A15))
    static let panel = Color(Color(hex: 0xFBF9F6), Color(hex: 0x2A211D))
    /// The chosen one in a group, also on top of a panel.
    static let raised = Color(Color(hex: 0xFFFFFF), Color(hex: 0x4A3D36))
    static let shadow = Color(Color(hex: 0x4A3020, opacity: 0.2), Color(hex: 0x000000, opacity: 0.42))
    static let accent = Color(Color(hex: 0x9F5437), Color(hex: 0xDD9A76))

    /// The four corners of design/DESIGN.md.
    enum corner { static let inner: CGFloat = 10, field: CGFloat = 14, group: CGFloat = 20, card: CGFloat = 26 }

    #if os(macOS)
    /// macOS has no text size that an app could follow, so here all of it is as the designer drew it.
    static func text(_ size: CGFloat, atMost: CGFloat? = nil) -> CGFloat { size }
    static func lines(_ most: Int) -> Int? { most }
    static let isLarge = false, isHuge = false, bar: CGFloat = 13
    static let title: CGFloat = 28, heading: CGFloat = 20, code: CGFloat = 44, wayWidth: CGFloat = 260, wayHeight: CGFloat = 44
    static let body: CGFloat = 15, small: CGFloat = 13, tap: CGFloat = 0, rowHeight: CGFloat = 32, choiceHeight: CGFloat = 30, cardPadding: CGFloat = 32
    #else
    /// iPhone and iPad text is larger, and everything you tap is at least 44 points high.
    @MainActor static var title: CGFloat { text(30) }
    @MainActor static var heading: CGFloat { text(22) }
    /// Six digits that two people compare.
    @MainActor static var code: CGFloat { text(44) }
    /// The buttons for signing in.
    static let wayWidth: CGFloat = 280, wayHeight: CGFloat = 50
    @MainActor static var body: CGFloat { text(17) }
    @MainActor static var small: CGFloat { text(15) }
    /// Small words beside others that can't move away: the top row and the bar above an open computer. As large as Apple's own bars get.
    @MainActor static var bar: CGFloat { TextSize.now.scaled(15, TextSize.now.isHuge ? .extraExtraExtraLarge : nil) }
    static let tap: CGFloat = 44, rowHeight: CGFloat = 44, choiceHeight: CGFloat = 36, cardPadding: CGFloat = 26
    #endif

    #if os(iOS)
    /// Text of the designer's `size`, as large as the person wants it. Every size of text goes through here.
    @MainActor static func text(_ size: CGFloat, atMost: CGFloat? = nil) -> CGFloat { min(TextSize.now.scaled(size), atMost ?? .infinity) }
    /// How many lines words may take that usually have to be short. Larger ones are never cut off.
    @MainActor static func lines(_ most: Int) -> Int? { isLarge ? nil : most }
    /// Larger than normal: what doesn't fit any more scrolls.
    @MainActor static var isLarge: Bool { TextSize.now.isLarge }
    /// One of the accessibility sizes: what is side by side goes below each other.
    @MainActor static var isHuge: Bool { TextSize.now.isHuge }
    #endif

    static let quick = Animation.easeOut(duration: 0.25)
    static let settle = Animation.timingCurve(0.3, 0.9, 0.3, 1, duration: 0.6)
    /// From the carousel to the list and back.
    static let glide = Animation.timingCurve(0.3, 0.9, 0.3, 1, duration: 0.5)
    static let dive = Animation.timingCurve(0.65, 0, 0.2, 1, duration: 0.8)
}

#if os(iOS)
/// The system's text size. Whoever reads it in a view is drawn again when it changes.
@MainActor @Observable
private final class TextSize {
    static let now = TextSize()
    private var category = UIApplication.shared.preferredContentSizeCategory
    private init() {
        NotificationCenter.default.addObserver(forName: UIContentSizeCategory.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { TextSize.now.category = UIApplication.shared.preferredContentSizeCategory }
        }
    }
    var isLarge: Bool { category > .large }
    var isHuge: Bool { category.isAccessibilityCategory }

    /// Small text grows more than large, as the system does it. At the normal size it is exactly `size`.
    func scaled(_ size: CGFloat, _ most: UIContentSizeCategory? = nil) -> CGFloat {
        guard category != .large else { return size }
        let style: UIFont.TextStyle = size >= 26 ? .largeTitle : size >= 20 ? .title2 : size >= 17 ? .body : .subheadline
        return UIFontMetrics(forTextStyle: style).scaledValue(for: size, compatibleWith: UITraitCollection(preferredContentSizeCategory: most ?? category))
    }
}
#endif

/// For something that scrolls: no higher than what is in it.
private struct AsHighAsItsContent: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let whole = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: whole.width, height: min(whole.height, proposal.height ?? .infinity))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// How a page fades out where it goes on.
@MainActor enum Fade {
    /// A whole line, so that the last one is always half gone, also where the edge falls between two lines. 24 at the normal size.
    static var line: CGFloat { max(Theme.text(20), Theme.body) * 1.2 }
    /// How much of the fade is there at the top: none at rest, all of it once a line is gone.
    nonisolated static func gone(_ y: CGFloat, _ line: CGFloat) -> CGFloat { min(1, max(0, -y / line)) }
    static func top(_ gone: CGFloat) -> LinearGradient { LinearGradient(colors: [.black.opacity(1 - gone), .black], startPoint: .top, endPoint: .bottom) }
}

/// As high as its content, and when there isn't room for that it scrolls and fades out where there is more.
struct FadingScroll<Content: View>: View {
    @ViewBuilder let content: Content
    /// How high the content is, and how much of that there is room for.
    @State private var all: CGFloat = 0
    @State private var shown: CGFloat = 0
    @State private var gone: CGFloat = 0
    /// Sizes are rounded, so a point too little is none.
    private var hasMore: Bool { all - shown > 1 }
    private var fade: CGFloat { hasMore ? Fade.line : 0 }

    var body: some View {
        AsHighAsItsContent {
            ScrollView {
                content.frame(maxWidth: .infinity).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { all = $0 }
                    .onGeometryChange(for: CGFloat.self) { [line = Fade.line] in Fade.gone($0.frame(in: .named("fading")).minY, line) } action: { gone = $0 }
                    .padding(.top, -fade)
            }
                .coordinateSpace(.named("fading"))
                // What VoiceOver or a keyboard brings into view stops at these margins. At the top the content begins higher by as much, so it stands as without one.
                .contentMargins(.vertical, fade, for: .scrollContent).scrollBounceBehavior(.basedOnSize).scrollIndicatorsFlash(onAppear: true)
                // While the height changes, the content is a fraction of a point too high for a moment. A Mac with a mouse then puts a bar beside it, and everything moves.
                .scrollIndicators(hasMore ? .automatic : .never)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shown = $0 }
                .mask { VStack(spacing: 0) { Fade.top(gone).frame(height: fade); Color.black; LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: fade) } }
        }
    }
}

extension View {
    /// With larger text it scrolls where it doesn't fit. At the normal size everything fits, and nothing is around it.
    @ViewBuilder @MainActor func scrollsWhenLarge() -> some View {
        if Theme.isLarge { FadingScroll { self } } else { self }
    }
}

extension View {
    /// "Are you sure?", the system's own. On iPhone and iPad that dialog would be a bubble without "Cancel", so there it is an alert.
    @MainActor func asksIfSure<Asked, Yes: View, Note: View>(_ title: String, _ asked: Binding<Asked?>, @ViewBuilder yes: @escaping (Asked) -> Yes, @ViewBuilder note: @escaping (Asked) -> Note) -> some View {
        let isAsked = Binding { asked.wrappedValue != nil } set: { if !$0 { asked.wrappedValue = nil } }
        #if os(iOS)
        return alert(title, isPresented: isAsked, presenting: asked.wrappedValue) { yes($0); Button("Cancel", role: .cancel) {} } message: { note($0) }
        #else
        return confirmationDialog(title, isPresented: isAsked, titleVisibility: .visible, presenting: asked.wrappedValue, actions: yes, message: note)
        #endif
    }
}

/// Side by side, and with large text below each other.
struct Beside<Content: View>: View {
    var spacing: CGFloat, below: CGFloat = 8, alignment = HorizontalAlignment.center
    @ViewBuilder let content: Content
    var body: some View {
        let way = Theme.isHuge ? AnyLayout(VStackLayout(alignment: alignment, spacing: below)) : AnyLayout(HStackLayout(spacing: spacing))
        way { content }
    }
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
        configuration.label.font(.system(size: Theme.body, weight: .semibold)).foregroundStyle(Theme.buttonText).multilineTextAlignment(Theme.isLarge ? .center : .leading)
            .padding(.horizontal, 30).padding(.vertical, Theme.isLarge ? 8 : 0).frame(minWidth: 132, minHeight: max(44, Theme.tap + 4)).background(Theme.button, in: .capsule)
            .opacity(enabled ? 1 : 0.35).scaleEffect(configuration.isPressed ? 0.97 : 1).animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// Two answers that weigh the same, side by side. Neither is the one we would like.
struct EvenButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: Theme.body, weight: .semibold)).foregroundStyle(Theme.text).multilineTextAlignment(.center)
            .padding(.horizontal, 12).padding(.vertical, Theme.isLarge ? 8 : 0).frame(maxWidth: .infinity, minHeight: max(44, Theme.tap + 6)).background(Theme.fill, in: .capsule)
            .contentShape(.capsule).scaleEffect(configuration.isPressed ? 0.97 : 1).animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct LinkButton: ButtonStyle {
    var inBar = false
    /// In a row of Settings. Below the row's words, with the largest text, it starts where they do.
    var inRow = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: inBar ? Theme.bar : Theme.small)).foregroundStyle(Theme.accent).multilineTextAlignment(Theme.isLarge ? .center : .leading).padding(.leading, inRow && Theme.isHuge ? 0 : 10).padding(.trailing, 10).padding(.vertical, 5).frame(minHeight: Theme.tap)
            .contentShape(.rect).opacity(enabled ? configuration.isPressed ? 0.6 : 1 : 0.35)
    }
}

struct QuietButton: ButtonStyle {
    var inBar = false
    func makeBody(configuration: Configuration) -> some View { Label(configuration: configuration, inBar: inBar) }
    private struct Label: View {
        let configuration: Configuration, inBar: Bool
        @State private var over = false
        var body: some View {
            configuration.label.font(.system(size: inBar ? Theme.bar : Theme.small)).foregroundStyle(over ? Theme.text : Theme.soft).padding(.horizontal, 13).frame(minHeight: max(30, Theme.tap))
                .background(over ? Theme.fill : .clear, in: .capsule).contentShape(.capsule).onHover { over = $0 }
        }
    }
}
