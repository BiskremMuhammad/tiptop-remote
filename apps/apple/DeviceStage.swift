import Observation
import RemoteKit
import SwiftUI

/// No press effect: the picture itself moves.
struct StillButton: ButtonStyle { func makeBody(configuration: Configuration) -> some View { configuration.label } }

/// The shadow on the ground. The numbers are fractions of the picture.
struct GroundShadow: Equatable {
    var x: CGFloat = 0.5
    var y: CGFloat
    var width: CGFloat = 0.72, height: CGFloat = 0.17
    var blur: CGFloat = 34

    /// Under a large picture. It follows the device while that turns.
    static func under(_ look: DeviceLook, step: Int) -> GroundShadow { GroundShadow(y: DeviceFloors.shadow(under: DeviceArt.floor(look, step: step))) }
}

struct DevicePicture: View {
    let image: CGImage?, look: DeviceLook
    /// Which picture of the turn it is.
    var step = 0
    let screen: OnScreen
    var size = ScreenSize.large
    /// Nil for the usual one.
    var shadow: GroundShadow?
    var body: some View {
        let shadow = shadow ?? .under(look, step: step)
        ZStack(alignment: .bottom) {
            GeometryReader { space in
                Ellipse().fill(Theme.shadow).frame(width: space.size.width * shadow.width, height: space.size.height * shadow.height).blur(radius: shadow.blur)
                    .position(x: space.size.width * shadow.x, y: space.size.height * shadow.y)
            }
            if let image { LitDevice(image: image, look: look, step: step, screen: screen, size: size) }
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

    /// `problem`: what went wrong with this computer.
    init(_ device: ViewerService.Device, _ account: AccountService?, _ problem: ViewerService.Problem?, signIn: @escaping () -> Void, open: @escaping () -> Void) {
        isSignIn = !device.isPaired && account.map { $0.phase != .active } ?? false
        name = isSignIn ? "Sign in" : problem?.canTryAgain == true ? "Try again" : device.isPaired ? "Open" : "Pair"
        run = isSignIn ? signIn : device.isReachable ? open : nil
    }
}

extension View {
    /// Return does this as well. Apart from the button that shows: SwiftUI keeps the first action that a button with this key had, so this one has to look things up when it is pressed.
    func onReturn(_ isOn: Bool = true, _ action: @escaping () -> Void) -> some View {
        background { if isOn { Button("Open", action: action).keyboardShortcut(.defaultAction).hidden().accessibilityHidden(true) } }
    }

    /// The large pictures are read before they are needed: of the computers near this one, or in a list only of the one that comes to the front.
    func preparing(_ devices: [ViewerService.Device], around index: Int, reach: Int?) -> some View {
        let looks = reach.map { reach in devices.indices.filter { abs($0 - index) <= reach }.map { devices[$0].look } } ?? []
        return task(id: looks) { await DeviceArt.prepare(looks); if !Task.isCancelled { RowArt.shared.largeCame() } }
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
    /// Where the middle of the device is in its picture once it faces you, from left to right.
    private(set) var middle: CGFloat = 0.5
    @ObservationIgnored private var playing: Task<Void, Never>?

    /// The one that turns right now.
    func turning(_ device: ViewerService.Device) -> CGImage? { device.id == id && frames.indices.contains(frame) ? frames[frame] : nil }
    /// Which picture that is.
    func step(of id: String?) -> Int { id == self.id && frames.indices.contains(frame) ? frame : 0 }

    func face(_ device: ViewerService.Device, still: Bool) {
        playing?.cancel()
        playing = Task {
            let loaded = await DeviceArt.turn(device.look)
            let middle = await Task.detached(priority: .userInitiated) { DeviceShape(loaded.last).bounds.midX }.value
            guard !Task.isCancelled, loaded.count == DeviceArt.frames else { return }
            self.middle = middle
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
    /// Half a second for a whole turn, by the clock: a busy device leaves pictures out and isn't slower.
    private func play(to end: Int) async {
        let from = frame, way = end > from ? 1 : -1, started = ContinuousClock.now, each = Duration.milliseconds(34)
        while frame != end {
            guard (try? await Task.sleep(until: started + each * (abs(frame - from) + 1), clock: .continuous)) != nil, !Task.isCancelled else { return }
            frame = from + way * min(abs(end - from), max(abs(frame - from) + 1, Int((ContinuousClock.now - started) / each)))
        }
    }
}
