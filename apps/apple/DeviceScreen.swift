import Observation
import RemoteKit
import SwiftUI

// What shows on the screens of the devices: the wallpaper that each computer really has, with the bar of its system over it.

extension DeviceArt {
    static let screens = (try? Data(contentsOf: folder.appending(path: "screens.json"))).map { DeviceScreens($0, steps: frames) } ?? DeviceScreens(Data(), steps: frames)
    /// Where the screen is once the device faces you, as fractions of the picture. Computers without a screen use their middle.
    static func screen(_ look: DeviceLook) -> CGRect { screens.shapes[look.hint]?.box ?? CGRect(x: 0.35, y: 0.35, width: 0.3, height: 0.3) }

    static let floors = DeviceFloors((try? Data(contentsOf: folder.appending(path: "floor.json"))) ?? Data(), steps: frames)
    /// Its lower edge at this step of the turn, as a fraction of the picture's height.
    static func floor(_ look: DeviceLook, step: Int) -> CGFloat? { floors.edge(look.hint, step: step) }
    /// How far down its picture moves meanwhile, so that all of them face you from the same line.
    static func shift(_ look: DeviceLook, step: Int) -> CGFloat { DeviceFloors.shift(floor(look, step: step), turned: CGFloat(step) / CGFloat(frames - 1)) }
}

/// How large a device is drawn: in front, in a row of the list, or in a choice of looks.
enum ScreenSize { case large, row, small
    fileprivate var height: Int { switch self { case .large: 640; case .row: 320; case .small: 160 } }
}

/// The wallpapers for the pictures, and the switches for them.
@MainActor @Observable
final class RealWallpapers {
    private(set) var isOn = true
    private var off: Set<String> = []
    private var shown = ShownWallpapers()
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
        Task { try? await Task.sleep(for: .milliseconds(400)); self.isRead = true }
    }

    /// With pictures that have no black screens there is nothing to ask for, and nothing to switch.
    var hasSwitches: Bool { rounds?.canShow == true }
    func isOn(for id: String) -> Bool { !off.contains(id) }
    func set(_ on: Bool) { rounds?.setOn(on); look() }
    func set(_ on: Bool, for id: String) { rounds?.setOn(on, for: id); look() }

    /// The app is in front, and where it has a lock, that is open. False ends a visit at once.
    func isInUse(_ now: Bool) { rounds?.isInUse = now }

    func on(_ id: String, _ system: HostSystem?) -> OnScreen {
        guard DeviceArt.screens.areBlack, isRead else { return .nothing }
        return shown.on(id, system, isWanted: isOn && isOn(for: id))
    }

    /// The list of computers that may be opened, and which system each of them runs.
    func list(_ now: [String: HostSystem?]) {
        guard now != computers else { return }
        computers = now
        shown.listed = Set(now.keys)
        look()
    }

    /// One may have come or gone.
    func look() {
        // The demo without wallpapers. Its Macs still show ours.
        guard let rounds else { shown.read([:], computers.compactMapValues { $0 }); return }
        latest += 1
        isOn = rounds.settings.isOn
        off = Set(computers.keys.filter { !rounds.settings.isOn(for: $0) })
        let mine = latest, store = rounds.store, before = shown, known = computers.compactMapValues { $0 }
        Task {
            let found = await Task.detached(priority: .userInitiated) {
                var found: [String: Wallpaper] = [:]
                for (id, system) in known {
                    guard let own = store.wallpaper(of: id) else { continue }
                    found[id] = .of(own, system, before: before[id])
                }
                return found
            }.value
            guard mine == self.latest else { return }
            self.shown.read(found, known)
            for old in before.all.values where !found.values.contains(old) { ScreenFaces.forget(old) }
            self.isRead = true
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
        let size: ScreenSize
    }
    final class Drawn: Sendable {
        let need: Need, faces: [ScreenFace]
        init(_ need: Need, _ faces: [ScreenFace]) { self.need = need; self.faces = faces }
    }

    private static let large = Shelf<UUID, Need, Drawn>(6), rows = Shelf<UUID, Need, Drawn>(24), small = Shelf<UUID, Need, Drawn>(40)
    /// The wallpaper that was drawn last, unpacked.
    private static let open = Shelf<UUID, UUID, CGImage>(1)
    private static let painter = Painter()

    private static func shelf(_ size: ScreenSize) -> Shelf<UUID, Need, Drawn> { switch size { case .large: large; case .row: rows; case .small: small } }
    static func ready(_ need: Need) -> Drawn? { shelf(need.size)[need] }
    /// It isn't shown any more. Its pixels don't stay in memory, and one that is still being drawn doesn't either.
    static func forget(_ wallpaper: Wallpaper) { large.forget(wallpaper.id); rows.forget(wallpaper.id); small.forget(wallpaper.id); open.forget(wallpaper.id) }
    static func draw(_ need: Need) async -> Drawn? {
        if let ready = ready(need) { return ready }
        return await painter.draw(need)
    }

    private actor Painter {
        func draw(_ need: Need) -> Drawn? {
            if let ready = ScreenFaces.ready(need) { return ready }
            guard !Task.isCancelled, let screens = DeviceArt.screens.shapes[need.shape]?.screens else { return nil }
            let image = need.wallpaper.flatMap { self.image($0) }
            // One that can't be opened isn't remembered as a screen that is off. The next time it is tried again.
            if need.wallpaper != nil, image == nil { return nil }
            let faces = screens.compactMap { screen in
                // In the small pictures a bar would only be a line.
                let bar = image == nil || need.size == .small ? nil : need.wallpaper.flatMap { wallpaper in screen.bar.flatMap { DeviceArt.load("bar-\(wallpaper.bar)-\($0)") } }
                return ScreenFace(wallpaper: image, bar: bar, ratio: screen.ratio, corner: screen.corner, pieces: screen.pieces, height: need.size.height)
            }
            guard faces.count == screens.count else { return nil }
            let drawn = Drawn(need, faces)
            return shelf(need.size).put(drawn, for: need, of: need.wallpaper?.id) ? drawn : nil
        }

        private func image(_ wallpaper: Wallpaper) -> CGImage? {
            if let image = open[wallpaper.id] { return image }
            guard let image = wallpaper.file.map(self.read) ?? DeviceArt.load("wall-mac") else { return nil }
            return open.put(image, for: wallpaper.id, of: wallpaper.id) ? image : nil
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
    var size = ScreenSize.large

    var body: some View {
        Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(1.25, contentMode: .fit)
            .overlay {
                // Light on the black glass, so that what mirrors in it stays.
                if screen != .nothing { Screens(look: look, step: step, screen: screen, size: size).compositingGroup().blendMode(.screen) }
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

    init(look: DeviceLook, step: Int, screen: OnScreen, size: ScreenSize) {
        self.look = look; self.step = step
        let need: ScreenFaces.Need? = if DeviceArt.screens.shapes[look.hint]?.screens.isEmpty != false { nil } else {
            switch screen {
            case .nothing: nil
            case .off: .init(wallpaper: nil, shape: look.hint, size: size)
            case .showing(let wallpaper): .init(wallpaper: wallpaper, shape: look.hint, size: size)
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
            let drawn = await ScreenFaces.draw(need)
            guard !Task.isCancelled else { return }
            // It can't be drawn. What was there before isn't true any more.
            guard let drawn else { layers = []; return }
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
                        let piece = both.1.pieces[number]
                        Image(decorative: piece.image, scale: 1).resizable().interpolation(.high).frame(width: piece.place.width, height: piece.place.height)
                            .modifier(OnGlass(flat: piece.flat.offsetBy(dx: -piece.place.minX, dy: -piece.place.minY), corners: both.0.corners(ofPiece: number, step: step), size: size))
                    }
                }
            }
        }
    }
}

/// Lays a flat picture onto a screen. While the device changes its size, this is worked out anew for each frame: a finished projection would be
/// at the end at once, and the wallpaper beside its screen until the device is there too.
private struct OnGlass: GeometryEffect {
    let flat: CGRect
    /// As fractions of the whole picture, which is as large as `size`.
    let corners: [CGPoint]
    var size: CGSize
    var animatableData: CGSize.AnimatableData { get { size.animatableData } set { size.animatableData = newValue } }

    func effectValue(size _: CGSize) -> ProjectionTransform {
        // Without a size there is nothing to see.
        Perspective(flat, onto: corners.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }).map(ProjectionTransform.init) ?? ProjectionTransform(CGAffineTransform(scaleX: 0, y: 0))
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
