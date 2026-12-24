import Observation
import RemoteKit
import SwiftUI

/// No press effect: the picture itself moves.
struct StillButton: ButtonStyle { func makeBody(configuration: Configuration) -> some View { configuration.label } }

struct DevicePicture: View {
    let image: CGImage?
    var body: some View {
        ZStack(alignment: .bottom) {
            GeometryReader { space in
                Ellipse().fill(Theme.shadow).frame(width: space.size.width * 0.72, height: space.size.height * 0.17).blur(radius: 34)
                    .position(x: space.size.width / 2, y: space.size.height * 0.895)
            }
            if let image { Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit) }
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

/// The outline of a device, without the air around it: for each line of its picture, from the first solid point to the last.
struct DeviceShape: Shape {
    private let lines: [ClosedRange<CGFloat>?]
    /// All of it, as fractions of the picture.
    let bounds: CGRect
    @MainActor private static var known: [DeviceLook: DeviceShape] = [:]

    @MainActor static func of(_ look: DeviceLook) -> DeviceShape {
        if let shape = known[look] { return shape }
        let shape = DeviceShape(DeviceArt.still(look))
        known[look] = shape
        return shape
    }

    private init(_ image: CGImage?) {
        let width = 300, height = 240
        var alpha = [UInt8](repeating: 0, count: width * height)
        alpha.withUnsafeMutableBytes {
            guard let image, let small = CGContext(data: $0.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return }
            small.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        let lines: [ClosedRange<CGFloat>?] = (0..<height).map { y in
            let solid = (0..<width).filter { alpha[y * width + $0] > 127 }
            return solid.isEmpty ? nil : CGFloat(solid.first!) / CGFloat(width)...CGFloat(solid.last! + 1) / CGFloat(width)
        }
        self.lines = lines
        let all = lines.compactMap { $0 }
        guard !all.isEmpty else { bounds = CGRect(x: 0, y: 0, width: 1, height: 1); return }
        let left = all.map(\.lowerBound).min()!, right = all.map(\.upperBound).max()!
        let top = CGFloat(lines.firstIndex { $0 != nil }!) / CGFloat(height), bottom = CGFloat(lines.lastIndex { $0 != nil }! + 1) / CGFloat(height)
        bounds = CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    func path(in rect: CGRect) -> Path {
        let height = rect.height / CGFloat(lines.count)
        return Path { path in
            for (y, line) in lines.enumerated() {
                guard let line else { continue }
                path.addRect(CGRect(x: rect.minX + line.lowerBound * rect.width, y: rect.minY + CGFloat(y) * height, width: (line.upperBound - line.lowerBound) * rect.width, height: height))
            }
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
    private var look: DeviceLook?
    private var frame = 0
    @ObservationIgnored private var playing: Task<Void, Never>?

    func image(for look: DeviceLook) -> CGImage? { look == self.look && frames.indices.contains(frame) ? frames[frame] : DeviceArt.still(look) }

    /// How far it has turned: 0 at rest, 1 when it faces you.
    func progress(for look: DeviceLook) -> CGFloat { look == self.look && frames.count > 1 ? CGFloat(frame) / CGFloat(frames.count - 1) : 0 }

    func face(_ look: DeviceLook, still: Bool) {
        playing?.cancel()
        playing = Task {
            let loaded = await DeviceArt.turn(look)
            guard !Task.isCancelled, loaded.count == DeviceArt.frames else { return }
            self.look = look; frames = loaded; frame = 0
            if still { frame = loaded.count - 1 } else { await play(to: loaded.count - 1) }
        }
    }
    func finished() async { await playing?.value }
    func goBack() {
        playing?.cancel()
        playing = Task {
            await play(to: 0)
            if !Task.isCancelled { frames = []; look = nil }   // tens of megabytes; not needed while idle
        }
    }
    private func play(to end: Int) async {
        while frame != end, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(34))
            if !Task.isCancelled { frame += frame < end ? 1 : -1 }
        }
    }
}
