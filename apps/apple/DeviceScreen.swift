import Observation
import RemoteKit
import SwiftUI

// What shows on the screens of the devices: the wallpaper that each computer really has, with the bar of its system over it.

extension DeviceArt {
    static let screens = (try? Data(contentsOf: folder.appending(path: "screens.json"))).map { DeviceScreens($0, steps: frames) } ?? DeviceScreens(Data(), steps: frames)
    /// Where the screen is once the device faces you, as fractions of the picture. Computers without a screen use their middle.
    static func screen(_ look: DeviceLook) -> CGRect { screens.shapes[look.hint]?.box ?? CGRect(x: 0.35, y: 0.35, width: 0.3, height: 0.3) }
}

/// One picture from a computer, or our own. The same one stays the same, with everything that was drawn from it.
final class Wallpaper: Hashable, Sendable {
    let id = UUID()
    /// A plain JPEG. Nil: ours.
    let file: Data?
    let system: HostSystem
    init(_ file: Data?, _ system: HostSystem) { self.file = file; self.system = system }
    static let ours = Wallpaper(nil, .mac)
    static func == (one: Wallpaper, other: Wallpaper) -> Bool { one === other }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

enum OnScreen: Hashable {
    /// Only what the picture of the device has there itself.
    case nothing
    case off
    case showing(Wallpaper)
}

/// The wallpapers for the pictures, and the switches for them.
@MainActor @Observable
final class RealWallpapers {
    private(set) var isOn = true
    private var off: Set<String> = []
    private var kept: [String: Wallpaper] = [:]
    private var isRead: Bool
    @ObservationIgnored private var computers: [String: HostSystem?] = [:]
    /// What is being read is only used if nothing changed meanwhile.
    @ObservationIgnored private var latest = 0
    @ObservationIgnored private let rounds: WallpaperRounds?

    init(_ rounds: WallpaperRounds?) {
        self.rounds = rounds
        isRead = rounds == nil
        guard rounds != nil else { return }
        // One that is here already is there at once. If it takes longer, the screens are dark until then.
        Task { try? await Task.sleep(for: .milliseconds(400)); isRead = true }
    }

    /// With pictures that have no black screens there is nothing to ask for, and nothing to switch.
    var hasSwitches: Bool { rounds != nil && DeviceArt.screens.areBlack }
    func isOn(for id: String) -> Bool { !off.contains(id) }
    func set(_ on: Bool) { rounds?.setOn(on); look() }
    func set(_ on: Bool, for id: String) { rounds?.setOn(on, for: id); look() }

    /// The app is in front, and where it has a lock, that is open. False ends a visit at once.
    func isInUse(_ now: Bool) { rounds?.isInUse = now && hasSwitches }

    /// Without a picture of its own only a Mac has something on its screen, and that is ours.
    func on(_ id: String, _ system: HostSystem?) -> OnScreen {
        guard DeviceArt.screens.areBlack, isRead else { return .nothing }
        guard let system else { return .off }
        if isOn, isOn(for: id), let own = kept[id] { return .showing(own) }
        return system == .mac ? .showing(.ours) : .off
    }

    /// The list of computers that may be opened, and which system each of them runs.
    func list(_ now: [String: HostSystem?]) {
        guard now != computers else { return }
        computers = now
        look()
    }

    /// One may have come or gone.
    func look() {
        guard let rounds else { return }
        latest += 1
        isOn = rounds.settings.isOn
        off = Set(computers.keys.filter { !rounds.settings.isOn(for: $0) })
        let mine = latest, store = rounds.store, before = kept, known = computers.compactMapValues { $0 }
        Task {
            let found = await Task.detached(priority: .userInitiated) {
                var found: [String: Wallpaper] = [:]
                for (id, system) in known {
                    guard let file = store.wallpaper(of: id)?.picture else { continue }
                    if let same = before[id], same.system == system, same.file == file { found[id] = same } else { found[id] = Wallpaper(file, system) }
                }
                return found
            }.value
            guard mine == latest else { return }
            kept = found
            isRead = true
        }
    }
}

// MARK: Drawing them

/// Draws what is on the screens of a shape, flat. One after the other and away from the main thread, so that never more than one large picture is open.
private enum ScreenFaces {
    struct Need: Hashable {
        /// Nil: switched off.
        let wallpaper: Wallpaper?
        /// The shape. The finish makes no difference.
        let shape: String
        let isSmall: Bool
        var key: NSString { "\(shape) \(isSmall) \(wallpaper?.id.uuidString ?? "off")" as NSString }
    }
    final class Drawn: Sendable {
        let need: Need, faces: [ScreenFace]
        init(_ need: Need, _ faces: [ScreenFace]) { self.need = need; self.faces = faces }
    }

    /// NSCache may be used from any thread.
    nonisolated(unsafe) private static let large = cache(4)
    nonisolated(unsafe) private static let small = cache(40)
    private static func cache(_ most: Int) -> NSCache<NSString, Drawn> { let cache = NSCache<NSString, Drawn>(); cache.countLimit = most; return cache }
    private static let painter = Painter()

    static func ready(_ need: Need) -> Drawn? { (need.isSmall ? small : large).object(forKey: need.key) }
    static func draw(_ need: Need) async -> Drawn? {
        if let ready = ready(need) { return ready }
        return await painter.draw(need)
    }

    private actor Painter {
        private var open: (wallpaper: Wallpaper, image: CGImage)?

        func draw(_ need: Need) -> Drawn? {
            if let ready = ScreenFaces.ready(need) { return ready }
            guard !Task.isCancelled, let screens = DeviceArt.screens.shapes[need.shape]?.screens else { return nil }
            let image = need.wallpaper.flatMap(image)
            let faces = screens.compactMap { screen in
                let bar = image == nil ? nil : need.wallpaper.flatMap { wallpaper in screen.bar.flatMap { DeviceArt.load("bar-\(wallpaper.system.rawValue)-\($0)") } }
                return ScreenFace(wallpaper: image, bar: bar, ratio: screen.ratio, corner: screen.corner, pieces: screen.pieces, height: need.isSmall ? 160 : 640)
            }
            guard faces.count == screens.count else { return nil }
            let drawn = Drawn(need, faces)
            (need.isSmall ? small : large).setObject(drawn, forKey: need.key)
            return drawn
        }

        private func image(_ wallpaper: Wallpaper) -> CGImage? {
            if let open, open.wallpaper == wallpaper { return open.image }
            guard let image = wallpaper.file.map(read) ?? DeviceArt.load("wall-mac") else { return nil }
            open = (wallpaper, image)
            return image
        }

        /// It was checked and made anew when it came. The limit is there once more all the same.
        private func read(_ file: Data) -> CGImage? {
            guard let source = CGImageSourceCreateWithData(file as CFData, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true,
                                                                   kCGImageSourceThumbnailMaxPixelSize: WallpaperFile.longestSide] as CFDictionary)
        }
    }
}

/// A picture of a device, with its screens lit.
struct LitDevice: View {
    let image: CGImage, look: DeviceLook
    /// Which picture of the turn it is.
    var step = 0
    let screen: OnScreen
    var isSmall = false

    var body: some View {
        Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(1.25, contentMode: .fit)
            .overlay {
                // Light on the black glass, so that what mirrors in it stays.
                if screen != .nothing { Screens(look: look, step: step, screen: screen, isSmall: isSmall).compositingGroup().blendMode(.screen) }
            }
            .compositingGroup()
            .accessibilityHidden(true)
    }
}

private struct Screens: View {
    let look: DeviceLook, step: Int
    private let need: ScreenFaces.Need?
    @State private var layers: [Layer]
    private struct Layer: Identifiable { let id = UUID(), drawn: ScreenFaces.Drawn }

    init(look: DeviceLook, step: Int, screen: OnScreen, isSmall: Bool) {
        self.look = look; self.step = step
        let need: ScreenFaces.Need? = if DeviceArt.screens.shapes[look.hint]?.screens.isEmpty != false { nil } else {
            switch screen {
            case .nothing: nil
            case .off: .init(wallpaper: nil, shape: look.hint, isSmall: isSmall)
            case .showing(let wallpaper): .init(wallpaper: wallpaper, shape: look.hint, isSmall: isSmall)
            }
        }
        self.need = need
        _layers = State(initialValue: need.flatMap(ScreenFaces.ready).map { [Layer(drawn: $0)] } ?? [])
    }

    var body: some View {
        GeometryReader { space in
            ZStack(alignment: .topLeading) {
                ForEach(layers) { layer in
                    faces(layer.drawn, space.size).frame(width: space.size.width, height: space.size.height, alignment: .topLeading).compositingGroup()
                        // The old one stays below until the new one is all there, so it never gets darker in between.
                        .transition(.asymmetric(insertion: .opacity, removal: .identity))
                }
            }
        }
        .allowsHitTesting(false)
        .task(id: need) { await show() }
    }

    private func show() async {
        guard let need else { layers = []; return }
        if layers.last?.drawn.need != need {
            let started = ContinuousClock.now
            guard let drawn = await ScreenFaces.draw(need), !Task.isCancelled else { return }
            // It comes softly when a wallpaper arrives. Another shape, or one that was here already, is simply there.
            let isNews = layers.last.map { $0.drawn.need.wallpaper != need.wallpaper } ?? (ContinuousClock.now - started > .milliseconds(400))
            let old = isNews ? layers.suffix(1) : []
            withAnimation(isNews ? .easeInOut(duration: 0.6) : nil) { layers = old + [Layer(drawn: drawn)] }
        }
        guard layers.count > 1, (try? await Task.sleep(for: .milliseconds(700))) != nil else { return }
        layers.removeFirst(layers.count - 1)
    }

    /// Until another shape is drawn, the old picture already lies on the new screen.
    private func faces(_ drawn: ScreenFaces.Drawn, _ size: CGSize) -> some View {
        let screens = DeviceArt.screens.shapes[look.hint]?.screens ?? []
        return ZStack(alignment: .topLeading) {
            ForEach(Array(zip(screens, drawn.faces).enumerated()), id: \.offset) { _, both in
                if both.0.pieces == both.1.pieces.count {
                    ForEach(both.1.pieces.indices, id: \.self) { number in
                        let piece = both.1.pieces[number], corners = both.0.corners(ofPiece: number, step: step).map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
                        if let way = Perspective(piece.flat.offsetBy(dx: -piece.place.minX, dy: -piece.place.minY), onto: corners) {
                            Image(decorative: piece.image, scale: 1).resizable().interpolation(.high).frame(width: piece.place.width, height: piece.place.height)
                                .projectionEffect(ProjectionTransform(way))
                                // Beside each other, two half covered points are one that is covered.
                                .frame(width: size.width, height: size.height, alignment: .topLeading).blendMode(.plusLighter)
                        }
                    }
                }
            }
        }
    }
}

private extension ProjectionTransform {
    init(_ way: Perspective) {
        self.init()
        (m11, m21, m31) = (way.a, way.b, way.c)
        (m12, m22, m32) = (way.d, way.e, way.f)
        (m13, m23, m33) = (way.g, way.h, way.i)
    }
}
