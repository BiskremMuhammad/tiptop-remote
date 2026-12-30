import RemoteKit
import SwiftUI

/// One icon instead of the bar over an open computer.
enum SmallControls {
    static let setting = "smallControls"
    /// Where the button stands. On its side a phone has another best place.
    static let places = ["smallControls.place", "smallControls.placeOnSide"]
    #if os(macOS)
    static let size: CGFloat = 32, pill: CGFloat = 72, tap: CGFloat = 32, sign: CGFloat = 14, still = TopEdge.stillWithMouse
    #else
    static let size: CGFloat = 36, pill: CGFloat = 88, tap: CGFloat = 44, sign: CGFloat = 16, still = TopEdge.stillToTouch
    #endif
}

/// Over the picture of another computer. Nothing shows through it, and it never fades.
struct RoundSign: View {
    enum Look { case usual, onTips, main }
    let icon: String
    var look = Look.usual
    var body: some View { Self.sign(icon, look).frame(width: SmallControls.size, height: SmallControls.size).roundGround(look) }
    static func sign(_ icon: String, _ look: Look) -> some View {
        Image(systemName: icon).font(.system(size: SmallControls.sign, weight: .medium)).foregroundStyle(look == .main ? Theme.buttonText : Theme.text)
    }
}
private extension View {
    /// A circle, or a pill when it is longer.
    func roundGround(_ look: RoundSign.Look) -> some View {
        background {
            switch look {
            case .usual: Capsule(style: .circular).fill(Theme.raised).shadow(color: Theme.shadow, radius: 18, y: 8)
            case .onTips: Capsule(style: .circular).fill(Theme.panel.opacity(0.8))
            case .main: Capsule(style: .circular).fill(Theme.button)
            }
        }
        .overlay { if look == .usual { Capsule(style: .circular).inset(by: -1).strokeBorder(Theme.line) } }
    }
}

/// The one button of the small controls. It opens them, and can be dragged along the top edge. With two or more displays it is a pill with two signs,
/// and still one thing.
struct SmallButton: View {
    let session: RemoteSession, isOnSide: Bool
    /// What one sees of it, in the window.
    @Binding var frame: CGRect
    /// How far down everything goes that belongs to it while the tips show.
    @Binding var below: CGFloat
    #if os(iOS)
    @Binding var sends: Bool
    #endif
    /// From the left. Below zero: nobody moved it yet.
    @AppStorage(SmallControls.places[0]) private var upright = -1.0
    @AppStorage(SmallControls.places[1]) private var side = -1.0
    @State private var press: PressOrDrag?
    @State private var dragged: CGFloat = 0
    #if os(iOS)
    @GestureState private var isDown = false
    #endif
    @AccessibilityFocusState private var isRead: Bool
    @Environment(\.layoutDirection) private var direction
    private var controls: SessionControls { session.controls }

    private var saved: Double { isOnSide ? side : upright }
    private var place: Double { saved >= 0 ? saved : !isOnSide ? 0.5 : direction == .rightToLeft ? 1 : 0 }
    private func save(_ place: Double) { if isOnSide { side = place } else { upright = place } }

    var body: some View {
        GeometryReader { space in
            let left = space.safeAreaInsets.leading, right = space.safeAreaInsets.trailing, width = space.size.width + left + right, size = SmallControls.size
            let wide = hasNext && !isOnSide ? SmallControls.pill : size, high = hasNext && isOnSide ? SmallControls.pill : size
            let there = TopEdge.middle(place, size: size, long: wide, width: width, left: left, right: right)
            let middle = TopEdge.middle(TopEdge.place(there + dragged, size: size, width: width, left: left, right: right), size: size, long: wide, width: width, left: left, right: right) - left
            button(wide, high) { save(TopEdge.place(there + $0, size: size, width: width, left: left, right: right)) }
                .position(x: middle, y: Self.top(isOnSide) + high / 2)
            if controls.tips != nil {
                Beneath(icon: CGRect(x: middle - wide / 2, y: Self.top(isOnSide), width: wide, height: high), isBeside: isOnSide, gap: isOnSide ? 8 : 6) {
                    Text("Controls and Leave").font(.system(size: Theme.body, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1).padding(.horizontal, 14).padding(.vertical, 4)
                        .background(Theme.panel.opacity(0.8), in: .capsule).accessibilityHidden(true)
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { below = $0 }
                }
                .allowsHitTesting(false).transition(.opacity)
            }
        }
        // Where it stands is measured from the left.
        .environment(\.layoutDirection, .leftToRight)
    }
    private static func top(_ isOnSide: Bool) -> CGFloat {
        #if os(macOS)
        8
        #else
        isOnSide ? 8 : 4
        #endif
    }

    private var hasNext: Bool { !session.displays.choice.isEmpty }
    /// Something of `SmallMessages` hangs below it.
    private var hasMessage: Bool { session.displays.note != nil || !session.files.isQuiet || controls.saysSlow }
    private func button(_ wide: CGFloat, _ high: CGFloat, _ drop: @escaping (CGFloat) -> Void) -> some View {
        let look: RoundSign.Look = controls.tips != nil ? .main : .usual, way = isOnSide ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        return way {
            if hasNext {
                RoundSign.sign(NextDisplaySign.icon, look).frame(maxWidth: .infinity, maxHeight: .infinity).modifier(grip(drop) { session.showNextDisplay() }).says("Next display", "D", always: true, isOff: hasMessage)
                    .accessibilityElement(children: .ignore).accessibilityLabel("Next display").accessibilityAddTraits(.isButton).accessibilityAction { session.showNextDisplay() }
            }
            RoundSign.sign("slider.horizontal.3", look).frame(maxWidth: .infinity, maxHeight: .infinity).modifier(grip(drop) { controls.toggle() }).says("Controls", "C", isOff: hasMessage)
                #if os(iOS)
                .modifier(SendsFiles(files: session.files, chooses: $sends))
                #endif
                .accessibilityElement(children: .ignore).accessibilityLabel(session.files.offers.isNew ? "Controls, files to save" : "Controls").accessibilityAddTraits(.isButton)
                .accessibilityFocused($isRead).accessibilityAction { controls.toggle() }
                .accessibilityAction(named: "Move left") { if let next = TopEdge.further(left: true, than: place) { save(next) } }
                .accessibilityAction(named: "Move right") { if let next = TopEdge.further(left: false, than: place) { save(next) } }
        }
        // More to press than one sees.
        .frame(width: max(wide, SmallControls.tap), height: max(high, SmallControls.tap))
        .environment(\.layoutDirection, direction)
        .background {
            Color.clear.frame(width: wide, height: high).roundGround(look).onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
        }
        .overlay {
            // On the sign of the controls.
            FilesDot(session: session, ring: Theme.raised, size: 10).offset(x: 1, y: -1).frame(width: SmallControls.size, height: SmallControls.size, alignment: .topTrailing)
                .frame(width: wide, height: high, alignment: isOnSide ? .bottom : .trailing).environment(\.layoutDirection, direction).allowsHitTesting(false)
        }
        #if os(iOS)
        // The system took the finger away.
        .onChange(of: isDown) { if !isDown { press = nil; dragged = 0 } }
        #endif
        .onChange(of: controls.isOpen) { if !controls.isOpen { isRead = true } }
    }
    /// A press on a sign, or a drag of the whole button.
    private func grip(_ drop: @escaping (CGFloat) -> Void, _ act: @escaping () -> Void) -> Held {
        #if os(macOS)
        Held(move: move) { up(drop, act) }
        #else
        Held(isDown: $isDown, move: move) { up(drop, act) }
        #endif
    }
    private struct Held: ViewModifier {
        #if os(iOS)
        let isDown: GestureState<Bool>
        #endif
        let move: (CGFloat, CGFloat) -> Void, up: () -> Void
        func body(content: Content) -> some View {
            #if os(macOS)
            // At the top of a window the system would move the window instead.
            content.contentShape(.rect).overlay { Grip(move: move, up: up) }
            #else
            content.contentShape(.rect).gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global).updating(isDown) { _, isDown, _ in isDown = true }
                .onChanged { IdleClose.touched(); move($0.translation.width, $0.translation.height) }.onEnded { move($0.translation.width, $0.translation.height); up() })
            #endif
        }
    }
    private func move(_ x: CGFloat, _ y: CGFloat) {
        if press == nil { press = PressOrDrag(still: SmallControls.still) }
        if let far = press?.moved(x, y) { dragged = far }
    }
    private func up(_ drop: (CGFloat) -> Void, _ act: () -> Void) {
        if press?.isDrag == true { drop(dragged) } else { act() }
        press = nil; dragged = 0
    }
}

/// Below something at the top, in the middle of it, or beside it. Never closer than 12 to the edges.
struct Beneath: Layout {
    let icon: CGRect
    var isBeside = false, gap: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            let size = subview.sizeThatFits(.init(width: bounds.width - 24, height: nil)), isOnRight = icon.midX > bounds.width / 2
            let x = isBeside ? (isOnRight ? icon.minX - gap - size.width : icon.maxX + gap) : max(12, min(bounds.width - 12 - size.width, icon.midX - size.width / 2))
            subview.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + (isBeside ? icon.midY - size.height / 2 : icon.maxY + gap)), proposal: .init(size))
        }
    }
}

/// What the bar would say, below the one button: about files, and for a moment that the connection is slow.
struct SmallMessages: View {
    let session: RemoteSession
    /// Of the button, in the window.
    let icon: CGRect
    private var saysSlow: Bool { session.controls.saysSlow }
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        GeometryReader { space in
            let room = space.frame(in: .global), isQuiet = session.files.isQuiet
            Beneath(icon: icon.offsetBy(dx: -room.minX, dy: -room.minY)) {
                VStack(spacing: 8) {
                    if !isQuiet || saysSlow {
                        ZStack { if isQuiet { SlowConnection(session: session) } else { FileStatus(files: session.files) } }
                            .padding(.horizontal, 16).frame(minHeight: 36).background(Theme.panel, in: .capsule).shadow(color: Theme.shadow, radius: 18, y: 8)
                            .transition(.opacity.combined(with: .offset(y: -8)))
                    }
                    DisplayNote(displays: session.displays)
                }
                .environment(\.layoutDirection, direction)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .animation(.easeOut(duration: 0.25), value: session.files.isQuiet && !saysSlow)
        .task(id: session.isSlow) {
            session.controls.saysSlow = session.isSlow
            // Cancelled: whoever comes next says it anew.
            if saysSlow, (try? await Task.sleep(for: .seconds(4))) != nil { session.controls.saysSlow = false }
        }
    }
}

#if os(macOS)
/// Mouse presses on something at the top of a window, where a press otherwise moves the window. Says how far the mouse went since it came down.
private struct Grip: NSViewRepresentable {
    let move: (CGFloat, CGFloat) -> Void
    let up: () -> Void
    func makeNSView(context: Context) -> Hand { Hand() }
    func updateNSView(_ hand: Hand, context: Context) { hand.move = move; hand.up = up }

    final class Hand: NSView {
        var move: ((CGFloat, CGFloat) -> Void)?, up: (() -> Void)?
        private var start: CGPoint?
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { start = event.locationInWindow; move?(0, 0) }
        override func mouseDragged(with event: NSEvent) { far(event) }
        override func mouseUp(with event: NSEvent) { guard start != nil else { return }; far(event); start = nil; up?() }
        private func far(_ event: NSEvent) { if let start { move?(event.locationInWindow.x - start.x, start.y - event.locationInWindow.y) } }
    }
}
#endif
