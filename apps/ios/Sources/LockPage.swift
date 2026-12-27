import RemoteKit
import SwiftUI

/// What the lock looks like. When it shows, and what opens it, is decided in `AppLock` and `LockKeeper`.
struct LockPage: View {
    /// How the page came to be there. None of it decides what may be seen.
    struct Motion {
        /// Goes up when the app is covered while something may still move. Everything on the page is new then, and stands still.
        var round = 0
        /// Nothing has happened since the app started, so the icon fades in.
        var isStart = true
        var cameFromPIN = false
    }
    let page: AppLock.Page, motion: Motion
    let canUsePIN: Bool, pinIsUsedUp: Bool
    let unlock: () -> Void
    let usePIN: () -> Void
    let typed: (String) -> Void
    @AppStorage("appearance") private var appearance = "auto"
    @Environment(\.verticalSizeClass) private var room
    @Environment(\.accessibilityReduceMotion) private var still

    private var question: PINQuestion? { if case .pin(let question) = page { question } else { nil } }
    private var asksPIN: Bool { question != nil }

    var body: some View {
        ZStack {
            Backdrop()
            content.id(motion.round).transition(.identity)
        }
        .foregroundStyle(Theme.text).font(.system(size: Theme.body))
        .preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
    }

    private var content: some View {
        ZStack {
            if page == .impossible {
                InsteadOfTheApp(title: "Tiptop can’t start", text: "This \(ThisDevice.name) has no passcode. Set one in the Settings app, then try again.") {
                    Button("Try again", action: unlock).buttonStyle(MainButton())
                }
                .transition(fade(0.2))
            } else {
                GeometryReader { space in
                    let safe = space.safeAreaInsets
                    LockLayout(glide: asksPIN ? 1 : 0, isWide: room == .compact, safe: safe) {
                        // With reduced motion there are two icons that fade, each in its own place.
                        Mark(fadesIn: motion.isStart).id(still && asksPIN).transition(fade(0.2))
                            .layoutValue(key: LockLayout.Part.self, value: .mark(still ? (asksPIN ? 1 : 0) : nil))
                        if page == .choices {
                            choices.transition(fade(motion.cameFromPIN ? 0.25 : 0.2, after: motion.cameFromPIN ? 0.1 : 0, out: 0.15))
                                .layoutValue(key: LockLayout.Part.self, value: .choices)
                        }
                        if let question {
                            pin(question).transition(fade(0.25, after: 0.1, out: 0.15)).layoutValue(key: LockLayout.Part.self, value: .pin)
                        }
                    }
                    .animation(still ? nil : Self.slowed(.easeInOut(duration: 0.35)), value: asksPIN)
                    .frame(width: space.size.width + safe.leading + safe.trailing, height: space.size.height + safe.top + safe.bottom)
                    .ignoresSafeArea()
                }
            }
        }
    }

    private var choices: some View {
        VStack(spacing: 4) {
            Button("Unlock", action: unlock).buttonStyle(MainButton()).keyboardShortcut(.defaultAction)
            if canUsePIN { Button("Use PIN", action: usePIN).buttonStyle(LinkButton()) }
            else if pinIsUsedUp {
                Text("Too many wrong PINs.").font(.system(size: Theme.small)).foregroundStyle(Theme.accent).multilineTextAlignment(.center).padding(.horizontal, 28).padding(.top, 10)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func pin(_ question: PINQuestion) -> some View {
        VStack(spacing: 6) {
            Text(question.title).fontWeight(.semibold).multilineTextAlignment(Theme.isLarge ? .center : .leading).padding(.bottom, 10)
            PINField(label: "Your PIN", done: typed)
            Button(Biometric.use, action: unlock).buttonStyle(LinkButton()).padding(.top, 4)
        }
        .padding(.horizontal, Theme.isLarge ? 24 : 0).scrollsWhenLarge()
    }

    /// With reduced motion everything takes 0.2 s at once.
    private func fade(_ seconds: Double, after delay: Double = 0, out: Double = 0.2) -> AnyTransition {
        let come = still ? Animation.easeOut(duration: 0.2) : .easeOut(duration: seconds).delay(delay), go = Animation.easeOut(duration: still ? 0.2 : out)
        return .asymmetric(insertion: .opacity.animation(Self.slowed(come)), removal: .opacity.animation(Self.slowed(go)))
    }

    /// TIPTOP_SLOW=20 leaves a test the time to leave in the middle.
    private static func slowed(_ animation: Animation) -> Animation {
        #if DEBUG
        if let slow = ProcessInfo.processInfo.environment["TIPTOP_SLOW"].flatMap(Double.init), slow > 0 { return animation.speed(1 / slow) }
        #endif
        return animation
    }
}

private struct Mark: View {
    let fadesIn: Bool
    @State private var isThere: Bool

    init(fadesIn: Bool) {
        self.fadesIn = fadesIn
        _isThere = State(initialValue: !fadesIn)
    }
    var body: some View {
        Image("Mark").resizable().interpolation(.high).aspectRatio(contentMode: .fit).accessibilityLabel("Tiptop Remote")
            .opacity(isThere ? 1 : 0).onAppear { withAnimation(.easeOut(duration: 0.2)) { isThere = true } }
    }
}

/// One icon with two places: alone on the page, or above the PIN's keys, smaller. In between it glides.
private struct LockLayout: Layout {
    enum Part: Equatable, LayoutValueKey {
        /// Its own place, or nil to go where `glide` says.
        case mark(CGFloat?)
        case choices, pin
        static let defaultValue = Part.choices
    }
    /// 0 alone, 1 with the keys.
    var glide: CGFloat
    let isWide: Bool, safe: EdgeInsets
    var animatableData: CGFloat { get { glide } set { glide = newValue } }

    /// The size of the keys, also while the icon glides back and they are gone already.
    struct Cache { var keys = CGSize.zero }
    func makeCache(subviews: Subviews) -> Cache { Cache() }
    func updateCache(_ cache: inout Cache, subviews: Subviews) {}

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize { proposal.replacingUnspecifiedDimensions() }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let room = CGRect(x: bounds.minX + safe.leading, y: bounds.minY + safe.top,
                          width: max(0, bounds.width - safe.leading - safe.trailing), height: max(0, bounds.height - safe.top - safe.bottom))
        if let keys = subviews.first(where: { $0[Part.self] == .pin }) { cache.keys = keys.sizeThatFits(ProposedViewSize(room.size)) }
        // Both widths include the room around the icon for its shadow. The picture is drawn for the large one.
        let large: CGFloat = 144
        // Large words above the keys take the icon's room.
        let small: CGFloat = isWide ? 108 : min(108, max(1, room.height - cache.keys.height - Self.gap - 16))

        for subview in subviews {
            switch subview[Part.self] {
            case .choices:
                subview.place(at: CGPoint(x: bounds.minX, y: bounds.minY + bounds.height * 0.635), anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: nil))
            case .pin:
                subview.place(at: keys(cache, in: room, small: small, markHeight: markHeight(subviews, small)), anchor: isWide ? .leading : .top, proposal: ProposedViewSize(room.size))
            case .mark(let own):
                let way = own ?? glide, height = subview.sizeThatFits(ProposedViewSize(width: small, height: nil)).height
                let alone = CGPoint(x: bounds.midX, y: bounds.minY + bounds.height * 0.46), beside = keys(cache, in: room, small: small, markHeight: height)
                let above = isWide ? CGPoint(x: beside.x - Self.gapWide - small / 2, y: room.midY) : CGPoint(x: room.midX, y: beside.y - Self.gap - height / 2)
                subview.place(at: CGPoint(x: alone.x + (above.x - alone.x) * way, y: alone.y + (above.y - alone.y) * way), anchor: .center,
                              proposal: ProposedViewSize(width: large + (small - large) * way, height: nil))
            }
        }
    }

    private static let gap: CGFloat = 60, gapWide: CGFloat = 72

    private func markHeight(_ subviews: Subviews, _ width: CGFloat) -> CGFloat {
        let mark = subviews.first { if case .mark = $0[Part.self] { true } else { false } }
        return mark?.sizeThatFits(ProposedViewSize(width: width, height: nil)).height ?? 0
    }

    /// Where the keys begin: icon, gap and keys together are in the middle. On a phone that lies on its side the keys need all the height.
    private func keys(_ cache: Cache, in room: CGRect, small: CGFloat, markHeight: CGFloat) -> CGPoint {
        isWide ? CGPoint(x: room.midX - (small + Self.gapWide + cache.keys.width) / 2 + small + Self.gapWide, y: room.midY)
               : CGPoint(x: room.midX, y: min(room.midY - (markHeight + Self.gap + cache.keys.height) / 2 + markHeight + Self.gap, max(room.minY, room.maxY - cache.keys.height)))
    }
}
