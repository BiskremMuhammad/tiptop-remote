import Observation
import RemoteKit
import SwiftUI

/// No press effect: the picture itself moves.
struct StillButton: ButtonStyle { func makeBody(configuration: Configuration) -> some View { configuration.label } }

struct DevicePicture: View {
    let image: CGImage?, look: DeviceLook
    /// Which picture of the turn it is.
    var step = 0
    let screen: OnScreen
    var body: some View {
        ZStack(alignment: .bottom) {
            GeometryReader { space in
                Ellipse().fill(Theme.shadow).frame(width: space.size.width * 0.72, height: space.size.height * 0.17).blur(radius: 34)
                    .position(x: space.size.width / 2, y: space.size.height * 0.895)
            }
            if let image { LitDevice(image: image, look: look, step: step, screen: screen) }
        }
    }
}

/// What the main button does right now. The picture above it does the same, so they can never differ.
@MainActor
struct MainAction {
    let name: String
    /// Signing in on both is the easy way. Pairing stays for whoever wants no account.
    let isSignIn: Bool
    /// Nil when it can't be done, as for a computer that is away.
    let run: (() -> Void)?

    init(_ device: ViewerService.Device, _ account: AccountService?, signIn: @escaping () -> Void, open: @escaping () -> Void) {
        isSignIn = !device.isPaired && account.map { $0.phase != .active } ?? false
        name = isSignIn ? "Sign in" : device.isPaired ? "Open" : "Pair"
        run = isSignIn ? signIn : device.isReachable ? open : nil
    }
}

extension View {
    /// Return does this as well. Apart from the button that shows: SwiftUI keeps the first action that a button with this key had, so this one has to look things up when it is pressed.
    func onReturn(_ isOn: Bool = true, _ action: @escaping () -> Void) -> some View {
        background { if isOn { Button("Open", action: action).keyboardShortcut(.defaultAction).hidden().accessibilityHidden(true) } }
    }

    /// The pictures of the computers near this one are read before they are needed.
    func preparing(_ devices: [ViewerService.Device], around index: Int) -> some View {
        let looks = devices.indices.filter { abs($0 - index) <= 3 }.map { devices[$0].look }
        return task(id: looks) { await DeviceArt.prepare(looks) }
    }

    /// Makes the device in this picture something to press. VoiceOver has the button for it.
    func pressable(_ image: CGImage?, look: DeviceLook, action: (() -> Void)?) -> some View { modifier(Pressable(image: image, look: look, action: action)) }
}

/// It gives a little under the finger, and light spreads over it from there.
private struct Pressable: ViewModifier {
    let image: CGImage?, look: DeviceLook, action: (() -> Void)?
    @State private var pressed = false
    @State private var touch = CGPoint.zero
    @State private var touches = 0
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        content
            .overlay {
                if touches > 0, let image {
                    RingOfLight(at: touch).id(touches).mask { Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fit) }
                        .blendMode(.plusLighter).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .scaleEffect(pressed && action != nil && !still ? 0.99 : 1).animation(.easeOut(duration: 0.12), value: pressed)
            .overlay {
                if let action {
                    Color.clear.contentShape(DeviceShape.of(look)).pointingHand()
                        .onTapGesture { point in
                            if !still { touch = point; touches += 1 }
                            action()
                        }
                        .onLongPressGesture(minimumDuration: .infinity, maximumDistance: 10) {} onPressingChanged: { pressed = $0 }
                        .onDisappear { pressed = false }
                        .accessibilityHidden(true)
                }
            }
            // Once it is over it goes, or it would play again when the computer comes back to the front.
            .task(id: touches) {
                guard touches > 0, (try? await Task.sleep(for: .seconds(RingOfLight.duration))) != nil else { return }
                touches = 0
            }
            .onChange(of: image == nil) { touches = 0 }
            .onDisappear { touches = 0 }
    }
}

private struct RingOfLight: View {
    static let duration = 0.65
    let at: CGPoint
    @State private var spread = 0.0
    init(at: CGPoint) { self.at = at }

    var body: some View {
        GeometryReader { space in Ring(spread: spread, size: space.size.width * 0.36).position(at) }
            .onAppear { withAnimation(.timingCurve(0.215, 0.61, 0.355, 1, duration: Self.duration)) { spread = 1 } }
    }

    private struct Ring: View, Animatable {
        var spread: Double
        let size: CGFloat
        var animatableData: Double { get { spread } set { spread = newValue } }
        var body: some View {
            let light = Color(hex: 0xFFDEC2)
            Circle().fill(RadialGradient(stops: [.init(color: light.opacity(0), location: 0.55), .init(color: light, location: 0.88), .init(color: light.opacity(0), location: 1)],
                                         center: .center, startRadius: 0, endRadius: size / 2))
                .frame(width: size, height: size).scaleEffect(0.2 + 0.8 * spread).opacity(0.55 * (1 - spread))
        }
    }
}

private extension View {
    /// Over it, on a Mac.
    @ViewBuilder func pointingHand() -> some View {
        #if os(macOS)
        if #available(macOS 15, *) { pointerStyle(.link) } else { modifier(HandCursor()) }
        #else
        self
        #endif
    }
}

#if os(macOS)
/// Before macOS 15. The cursor stays as it was set, also when what it was over goes away.
private struct HandCursor: ViewModifier {
    @State private var over = false
    func body(content: Content) -> some View {
        content.onHover { over = $0; ($0 ? NSCursor.pointingHand : .arrow).set() }
            .onDisappear { if over { NSCursor.arrow.set() } }
    }
}
#endif

/// Plays the device turning to face you, and back.
@MainActor @Observable
final class TurnPlayer {
    private var frames: [CGImage] = []
    /// Which computer it is. Another one may look the same.
    private var id: String?
    private var frame = 0
    @ObservationIgnored private var playing: Task<Void, Never>?

    func image(of device: ViewerService.Device) -> CGImage? { device.id == id && frames.indices.contains(frame) ? frames[frame] : DeviceArt.still(device.look) }
    /// Only those that can be seen or are about to be: the one in front, its neighbours, and one more on each side for while they move.
    func image(of device: ViewerService.Device, away: Int) -> CGImage? { away == 0 ? image(of: device) : abs(away) <= 2 ? DeviceArt.still(device.look) : nil }
    /// Which picture that is.
    func step(of id: String?) -> Int { id == self.id && frames.indices.contains(frame) ? frame : 0 }

    /// How far it has turned: 0 at rest, 1 when it faces you.
    func progress(of id: String?) -> CGFloat { frames.count > 1 ? CGFloat(step(of: id)) / CGFloat(frames.count - 1) : 0 }

    func face(_ device: ViewerService.Device, still: Bool) {
        playing?.cancel()
        playing = Task {
            let loaded = await DeviceArt.turn(device.look)
            guard !Task.isCancelled, loaded.count == DeviceArt.frames else { return }
            id = device.id; frames = loaded; frame = 0
            if still { frame = loaded.count - 1 } else { await play(to: loaded.count - 1) }
        }
    }
    func finished() async { await playing?.value }
    func goBack(still: Bool) {
        playing?.cancel()
        if still { frames = []; id = nil; frame = 0; return }
        playing = Task {
            await play(to: 0)
            if !Task.isCancelled { frames = []; id = nil }   // tens of megabytes; not needed while idle
        }
    }
    private func play(to end: Int) async {
        while frame != end, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(34))
            if !Task.isCancelled { frame += frame < end ? 1 : -1 }
        }
    }
}
