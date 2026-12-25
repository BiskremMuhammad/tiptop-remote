import Observation
import RemoteKit
import SwiftUI
#if os(iOS)
import UIKit.UIGestureRecognizerSubclass
#endif

// The home screen as a list. The large picture that glides to the middle belongs to the stage; at rest, each row has its own small one.

/// The choice of the view, remembered on this device. Only the button changes it, so nothing else can lose it.
enum HomeStyle {
    static let key = "homeIsList"
    /// With fewer than two computers there is nothing to list.
    static func shows(_ wanted: Bool, _ count: Int) -> Bool { wanted && count > 1 }
}

/// Shows what one will get, not what there is.
struct HomeStyleButton: View {
    @Binding var isList: Bool
    #if os(macOS)
    private static let size: CGFloat = 18
    #else
    private static let size: CGFloat = 20
    #endif

    var body: some View {
        Button { isList.toggle() } label: {
            ZStack {
                HomeStyleIcon(list: true).opacity(isList ? 0 : 1)
                HomeStyleIcon(list: false).opacity(isList ? 1 : 0)
            }
            // In place, also with reduced motion.
            .animation(.easeInOut(duration: 0.2), value: isList)
            .frame(width: Self.size, height: Self.size)
            // As wide as the button for the theme next to it.
            .padding(.horizontal, (18 - Self.size) / 2)
        }
        .help(isList ? "Show as carousel" : "Show as list").accessibilityLabel(isList ? "Show as carousel" : "Show as list")
    }
}

/// Chosen by the owner: three rows that get stronger from top to bottom, and one computer between two others. From the designer's 3-pile-list.svg and show-carousel.svg; the rows are 55, 80 and 100% strong.
struct HomeStyleIcon: View {
    let list: Bool
    var body: some View {
        Canvas { context, size in
            let drawn: CGFloat = list ? 20 : 18
            context.scaleBy(x: size.width / drawn, y: size.height / drawn)
            if list {
                for (y, strength) in [(1.9, 0.55), (8, 0.8), (14.1, 1)] as [(CGFloat, Double)] {
                    context.opacity = strength
                    for (x, width) in [(1.6, 4.6), (7.7, 10.7)] as [(CGFloat, CGFloat)] {
                        context.fill(Path(roundedRect: CGRect(x: x, y: y, width: width, height: 4), cornerRadius: 1.3), with: .foreground)
                    }
                }
            } else {
                context.fill(Path(roundedRect: CGRect(x: 4.2, y: 3, width: 9.6, height: 12), cornerRadius: 2.2), with: .foreground)
                for x in [1.3, 16.7] as [CGFloat] {
                    context.stroke(Path { $0.move(to: CGPoint(x: x, y: 5.8)); $0.addLine(to: CGPoint(x: x, y: 12.2)) }, with: .foreground, style: StrokeStyle(lineWidth: 1.7, lineCap: .round))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

extension AnyTransition {
    /// The list goes by itself, and is taken away once nothing of it is left.
    static var ofList: AnyTransition { .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.25).delay(0.2)), removal: .identity) }
    /// What belongs to only one of the two views goes at once, and comes when the pictures have almost arrived.
    static var ofOneView: AnyTransition { .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.25).delay(0.2)), removal: .opacity.animation(.easeOut(duration: 0.15))) }
}

/// The pictures for the rows: less than a megabyte each instead of six. Made from the large ones, away from the main thread and one after the other.
@MainActor @Observable
final class RowArt {
    static let shared = RowArt()
    private(set) var images: [DeviceLook: CGImage] = [:]
    /// Changes when large pictures were read, so that the stage takes them.
    private(set) var large = 0
    func largeCame() { large += 1 }

    private struct Made: @unchecked Sendable { let image: CGImage?, shape: DeviceShape }

    /// Only those of `looks` stay.
    func prepare(_ looks: [DeviceLook]) async {
        for look in Set(looks) where images[look] == nil || !DeviceShape.isKnown(look) {
            let made = await Task.detached(priority: .userInitiated) { () -> Made? in
                guard let full = DeviceArt.load("\(look.id)-00") else { return nil }
                return Made(image: Self.smaller(full), shape: DeviceShape(full))
            }.value
            if Task.isCancelled { return }
            guard let made else { continue }
            DeviceShape.keep(made.shape, of: look)
            images[look] = made.image
        }
        images = images.filter { looks.contains($0.key) }
    }

    /// As sharp as the largest row needs it on a phone with three pixels for a point.
    nonisolated private static func smaller(_ image: CGImage) -> CGImage? {
        let width = 480, height = width * image.height / image.width
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

/// Belongs to the stage, and says when its pictures have arrived in their rows. A clock can't know it: on a busy device the glide begins late, and it would be hidden before anybody saw it.
struct Arrival: ViewModifier {
    let showsRows: Bool
    @Binding var isThere: Bool
    /// Another change may come before the last one is over. Only the end of the newest counts.
    @State private var changes = Changes()
    private final class Changes { var last = 0 }

    func body(content: Content) -> some View {
        content.transaction(value: showsRows) { change in
            changes.last += 1
            change.addAnimationCompletion { [mine = changes.last] in if mine == changes.last { isThere = showsRows } }
        }
        .onAppear { isThere = showsRows }
        .onChange(of: showsRows) { if !showsRows { isThere = false } }
    }
}

/// How far the list has been scrolled. On its own, so that only the pictures on the stage follow it and not the whole home screen.
@MainActor @Observable
final class ListScroll { var y: CGFloat = 0 }

struct FollowsScroll: ViewModifier {
    let scroll: ListScroll, isOn: Bool
    func body(content: Content) -> some View { content.offset(y: isOn ? scroll.y : 0) }
}

@MainActor
extension HomeList {
    /// The whole picture of a device in a row, with the air around it.
    func picture(_ look: DeviceLook) -> CGSize { DeviceShape.of(look).picture(within: device) }
    /// The middle of that picture when the device itself stands in the middle of `place`.
    func center(_ look: DeviceLook, at place: CGPoint) -> CGPoint {
        let device = DeviceShape.of(look).bounds, size = picture(look)
        return CGPoint(x: place.x - (device.midX - 0.5) * size.width, y: place.y - (device.midY - 0.5) * size.height)
    }
    /// So small, the shadow lies closer to the feet. `scale`: how much smaller the picture is shown than it is drawn.
    func shadow(_ look: DeviceLook, scale: CGFloat = 1) -> GroundShadow {
        let device = DeviceShape.of(look).bounds, high = device.width * 1.25   // the device's width as a fraction of the picture's height
        return GroundShadow(x: device.midX, y: device.maxY + high * 0.015, width: device.width * 1.04, height: high * 0.13, blur: max(3, device.width * picture(look).width * 0.055) / scale)
    }
}

extension ViewerService.Device {
    @MainActor func state(_ account: AccountService?) -> String {
        !isReachable ? (account?.phase == .active ? "Offline" : "Not on this network") : !isPaired ? "New" : endpoint == nil ? "Ready, over the internet" : "Ready"
    }
    var rowOpacity: Double { isReachable ? 1 : 0.45 }
}

/// There is none at rest. It comes with the first 24 points of scrolling.
private struct TopFade: View {
    let scroll: ListScroll
    /// Slow at its beginning, or a dark device would show a straight edge there.
    private static let curve: [(place: CGFloat, strength: Double)] = [(0, 0), (0.3, 0.12), (0.65, 0.55), (1, 1)]
    var body: some View {
        let gone = min(1, max(0, -scroll.y / 24))
        LinearGradient(stops: Self.curve.map { .init(color: .black.opacity(1 - gone * (1 - $0.strength)), location: $0.place) }, startPoint: .top, endPoint: .bottom)
    }
}

struct HomeListView: View {
    let viewer: ViewerService, account: AccountService?, plan: HomeList, scroll: ListScroll
    /// Where the list may begin, from the top of the screen.
    let top: CGFloat
    /// The computer that somebody tried to open. A message belongs to it.
    let asked: String?
    /// What the keyboard covers.
    var keyboard: CGFloat = 0
    /// Whether the words are there, whether the pictures have arrived, and whether a press opens something.
    let shows: Bool, atRest: Bool, canPress: Bool
    @Binding var extra: CGFloat
    let main: (ViewerService.Device) -> MainAction
    let pair: (ViewerService.Device) -> Void
    let changeLook: (ViewerService.Device) -> Void
    /// VoiceOver is on this one.
    let looksAt: (ViewerService.Device) -> Void
    @State private var removing: ViewerService.Device?
    @State private var renaming: String?
    /// Of the list itself, without what the keyboard covers.
    @State private var height: CGFloat = 0
    /// Chosen with the arrow keys. Before that, Return opens nothing.
    @State private var marked: String?
    @AccessibilityFocusState private var heard: String?
    /// How much room the message of a computer that isn't in the list any more takes at the bottom.
    @State private var lostHeight: CGFloat = 0

    /// The list begins a little above its first row, and what scrolls up there fades away over this height.
    #if os(macOS)
    private static let above: CGFloat = 10, fade: CGFloat = 20
    #else
    private static let above: CGFloat = 8, fade: CGFloat = 24
    #endif

    var body: some View {
        ScrollViewReader { reader in
            list.onChange(of: marked) { if let marked { reader.scrollTo(marked) } }
                // The keyboard is there a moment after the field. Only when the list itself has become lower can it scroll as far as it has to.
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                .task(id: height) {
                    guard keyboard > 0, let name = renaming else { return }
                    // Lower already, the list may still not scroll that far for a moment, longer on a busy device. So this asks until the row is there.
                    for _ in 0..<10 {
                        bring(name, reader)
                        guard (try? await Task.sleep(for: .milliseconds(300))) != nil, renaming == name else { return }
                    }
                }
                .background { keys }
        }
        .padding(.top, top - Self.above).padding(.bottom, keyboard)
        .animation(shows ? .easeOut(duration: 0.25).delay(0.2) : .easeOut(duration: 0.15)) { $0.opacity(shows ? 1 : 0) }
        .allowsHitTesting(shows).accessibilityHidden(!shows)
        .onChange(of: shows) { renaming = nil; marked = nil }
        .onChange(of: heard) { if let device = viewer.devices.first(where: { $0.id == heard }) { looksAt(device) } }
        .confirmationDialog("Remove \(removing?.name ?? "")?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, titleVisibility: .visible, presenting: removing) { device in
            Button("Remove", role: .destructive) { viewer.remove(device) }
        } message: { _ in Text("To open it again, pair with it again.") }
    }

    private var start: CGFloat { plan.first - top + Self.above }

    private var list: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(viewer.devices) { device in
                    let main = main(device)
                    ListRow(device: device, state: device.state(account), problem: device.id == asked ? viewer.problem : nil, isMarked: device.id == marked, main: main, plan: plan, image: RowArt.shared.images[device.look], hasPicture: atRest,
                            screen: viewer.pictures.on(device.id, device.system), canPress: canPress && renaming == nil, extra: $extra,
                            renaming: Binding { renaming == device.id } set: { renaming = $0 ? device.id : nil }, rename: { viewer.rename(device, to: $0) }) { actions(device, main) }
                        .accessibilityFocused($heard, equals: device.id).id(device.id)
                }
            }
            .frame(width: plan.wide).frame(maxWidth: .infinity)
            #if os(iOS)
            .background { FingerWatch() }
            #endif
            .onGeometryChange(for: CGFloat.self) { [start] in $0.frame(in: .named("list")).minY - start } action: { scroll.y = $0 }
        }
        // As margins and not as padding: a row that is brought into view then stands clear of the fades.
        .contentMargins(.top, start, for: .scrollContent).contentMargins(.bottom, plan.below + lostHeight, for: .scrollContent)
        .coordinateSpace(.named("list"))
        // Not only hidden: with a mouse a Mac would show the bar all the same, and it would push the rows aside.
        .scrollBounceBehavior(.basedOnSize).scrollIndicators(.never)
        .mask {
            VStack(spacing: 0) {
                TopFade(scroll: scroll).frame(height: Self.fade)
                Color.black
            }
        }
        .overlay(alignment: .bottom) {
            if plan.scrolls {
                LinearGradient(colors: [Theme.base.opacity(0), Theme.base.opacity(0.9)], startPoint: .top, endPoint: .bottom).frame(height: plan.fade).allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) { lost }
    }

    /// A message stands in the row of its computer. When that one is gone from the list, it stands at the bottom, and every row can still be scrolled clear of it.
    @ViewBuilder private var lost: some View {
        if let problem = viewer.problem, !viewer.devices.contains(where: { $0.id == asked }) {
            Text(problem).font(.system(size: plan.state)).foregroundStyle(Theme.accent).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20).padding(.vertical, 12).background(Theme.panel, in: .rect(cornerRadius: 20)).shadow(color: Theme.shadow, radius: 18, y: 8)
                .frame(maxWidth: 420).padding(.horizontal, 16).padding(.bottom, plan.least)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { lostHeight = $0 }
                .onDisappear { lostHeight = 0 }
        }
    }

    /// A row that the keyboard would cover comes up, just as far as it has to.
    private func bring(_ id: String, _ reader: ScrollViewProxy) {
        guard let row = viewer.devices.firstIndex(where: { $0.id == id }) else { return }
        let end = start + CGFloat(row + 1) * plan.row + scroll.y
        if end > height { withAnimation { reader.scrollTo(id, anchor: .bottom) } }
    }

    /// On the Mac the arrow keys choose, and Return opens what was chosen.
    @ViewBuilder private var keys: some View {
        #if os(macOS)
        if shows, canPress, renaming == nil {
            Group {
                Button("Previous computer") { mark(-1) }.keyboardShortcut(.upArrow, modifiers: [])
                Button("Next computer") { mark(1) }.keyboardShortcut(.downArrow, modifiers: [])
                // Looked up when it is pressed: SwiftUI keeps the first action that a button with this key had.
                if marked != nil { Button("Open") { if let device = viewer.devices.first(where: { $0.id == marked }) { main(device).run?() } }.keyboardShortcut(.defaultAction) }
            }
            .hidden().accessibilityHidden(true)
        }
        #endif
    }
    private func mark(_ by: Int) {
        let devices = viewer.devices
        guard let now = devices.firstIndex(where: { $0.id == marked }) else { marked = (by > 0 ? devices.first : devices.last)?.id; return }
        if devices.indices.contains(now + by) { marked = devices[now + by].id }
    }

    @ViewBuilder private func actions(_ device: ViewerService.Device, _ main: MainAction) -> some View {
        if device.isPaired { Button("Rename") { renaming = device.id } }
        if main.isSignIn, device.isReachable { Button("Pair without an account") { pair(device) } }
        Button("Change look") { changeLook(device) }
        if device.isPaired, device.isOwnPair, !device.isReachable { Button("Remove", role: .destructive) { removing = device } }
    }
}

private struct ListRow<Actions: View>: View {
    let device: ViewerService.Device, state: String, problem: String?, isMarked: Bool, main: MainAction, plan: HomeList
    let image: CGImage?
    /// Until then the picture is still on the stage. The one here is ready all the same, or its screen would be dark for a moment.
    let hasPicture: Bool
    let screen: OnScreen, canPress: Bool
    @Binding var extra: CGFloat
    @Binding var renaming: Bool
    let rename: (String) -> Void
    @ViewBuilder let actions: Actions

    var body: some View {
        if renaming {
            HStack(spacing: plan.gap - 10) {
                picture
                EditableName(device.name, "Rename \(device.name)", size: plan.name, inRow: true, editing: $renaming, save: rename).padding(.trailing, 6)
            }
            .padding(.leading, plan.inset).frame(width: plan.wide, height: plan.row)
        } else { row }
    }

    private var row: some View {
        Button { main.run?() } label: { label }
        .buttonStyle(RowButton(isMarked: isMarked)).disabled(!canPress || main.run == nil)
        // One element, with everything the menu has.
        .accessibilityElement(children: .ignore).accessibilityLabel(device.name).accessibilityValue(problem ?? state).accessibilityAddTraits(.isButton)
        .accessibilityHint(device.isReachable ? main.name : "").accessibilityAction { if canPress { main.run?() } }.accessibilityActions { actions }
        .overlay(alignment: .topTrailing) {
            Menu { actions } label: { dots }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .frame(height: plan.row).padding(.trailing, 6).accessibilityHidden(true)
        }
        #if os(iOS)
        // While it is held, the row lies on a plate of its own.
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contextMenu { actions } preview: {
            label.overlay(alignment: .topTrailing) { dots.frame(height: plan.row).padding(.trailing, 6) }
                .foregroundStyle(Theme.text).background(Theme.panel).contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        #else
        .contextMenu { actions }
        #endif
        .onDisappear { if problem != nil { extra = 0 } }
    }

    private var label: some View {
        HStack(alignment: .top, spacing: plan.gap) {
            picture
            words
        }
        .padding(.leading, plan.inset).frame(width: plan.wide, alignment: .topLeading).contentShape(.rect)
    }
    private var dots: some View {
        Image(systemName: "ellipsis").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.soft).frame(width: 44, height: 44).contentShape(.rect)
    }

    private var picture: some View {
        let look = device.look, size = plan.picture(look), center = plan.center(look, at: CGPoint(x: plan.slot / 2, y: plan.row / 2 - 1))
        return ZStack {
            if let image {
                DevicePicture(image: image, look: look, screen: screen, size: .row, shadow: plan.shadow(look)).frame(width: size.width, height: size.height).position(center)
            }
        }
        .animation(nil) { $0.opacity(hasPicture ? device.rowOpacity : 0) }
        .frame(width: plan.slot, height: plan.row).accessibilityHidden(true)
    }

    /// The lines of the name and the state, as high as the designer counts them.
    private var lines: CGFloat { plan.name * 1.25 + 3 + plan.state * 1.25 }

    @ViewBuilder private var words: some View {
        let isNew = device.isReachable && !device.isPaired
        if let problem {
            // It may be long. It begins a little higher, and the row grows with it.
            VStack(alignment: .leading, spacing: 3) {
                name
                Text(problem).font(.system(size: plan.state)).foregroundStyle(Theme.accent).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, (plan.row - lines) / 2 - 8).padding(.bottom, 2).padding(.trailing, 50)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { extra = max(0, $0 - plan.row) }
            .frame(maxWidth: .infinity, minHeight: plan.row, alignment: .topLeading)
            .onDisappear { extra = 0 }
        } else {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    name
                    Text(state).font(.system(size: plan.state)).foregroundStyle(Theme.soft).lineLimit(2).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                if isNew { Text(main.name).font(.system(size: plan.state, weight: .semibold)).foregroundStyle(Theme.accent) }
            }
            .padding(.trailing, 52).frame(maxWidth: .infinity, minHeight: plan.row, alignment: .leading)
        }
    }
    private var name: some View {
        Text(device.name).font(.system(size: plan.name, weight: .semibold)).foregroundStyle(device.isReachable ? Theme.text : Theme.soft).lineLimit(1)
    }
}

private struct RowButton: ButtonStyle {
    let isMarked: Bool
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration, isMarked: isMarked) }
    private struct Row: View {
        let configuration: Configuration, isMarked: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var over = false
        #if os(iOS)
        /// iOS lifts a row that is held, with a shadow under it, and ends the press a moment later. A row without a ground would let the shadow through:
        /// pressed, it has the page's own colour, which nobody sees, and then the plate.
        @State private var isHeld = false
        #endif
        var body: some View {
            configuration.label
                #if os(iOS)
                .background { if isHeld || configuration.isPressed { RoundedRectangle(cornerRadius: 20, style: .continuous).fill(isHeld ? Theme.panel : Theme.base) } }
                .onChange(of: configuration.isPressed) { _, isPressed in
                    isHeld = !isPressed && enabled && Finger.isDown
                    if isHeld { Finger.left = { isHeld = false } }
                }
                #endif
                .background(isMarked || enabled && (over || configuration.isPressed) ? Theme.fill : .clear, in: .rect(cornerRadius: 20))
                #if os(macOS)
                .onHover { over = $0 }
                #endif
        }
    }
}

/// What the stage shows of one computer: the large picture as soon as it was read, and until then the small one of its row.
@MainActor
func stagePicture(_ device: ViewerService.Device, turn: TurnPlayer, away: Int, inList: Bool, atRest: Bool) -> (image: CGImage?, size: ScreenSize) {
    let art = RowArt.shared
    _ = art.large
    if away == 0, let turning = turn.turning(device) { return (turning, .large) }
    if inList ? away == 0 && !atRest : abs(away) <= 2, let large = DeviceArt.ready(device.look) { return (large, .large) }
    if let small = art.images[device.look] { return (small, .row) }
    return (!inList && abs(away) <= 2 ? DeviceArt.still(device.look) : nil, .large)
}

#if os(iOS)
/// Whether a finger is down and still where it began. SwiftUI doesn't say so once iOS has taken the touch for a menu.
@MainActor
private enum Finger {
    static var isDown = false {
        didSet { if !isDown, let tell = left { left = nil; tell() } }
    }
    /// Only the row that is held hears of it. When every row heard of every touch, a tap in the menu did nothing.
    static var left: (() -> Void)?
}

/// It only watches: nothing is taken away from the rows, the scrolling or the menus.
private struct FingerWatch: UIViewRepresentable {
    func makeUIView(context: Context) -> Watcher { Watcher() }
    func updateUIView(_ view: Watcher, context: Context) {}

    final class Watcher: UIView {
        private let touches = Touches()
        override func willMove(toWindow new: UIWindow?) {
            touches.view?.removeGestureRecognizer(touches)
            new?.addGestureRecognizer(touches)
        }
    }

    final class Touches: UIGestureRecognizer {
        private var start = CGPoint.zero
        init() { super.init(target: nil, action: nil); cancelsTouchesInView = false; delaysTouchesEnded = false }
        override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            start = location(in: nil); Finger.isDown = numberOfTouches == 1
        }
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            let to = location(in: nil)
            if Finger.isDown, hypot(to.x - start.x, to.y - start.y) > 8 { Finger.isDown = false }
        }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
        override func reset() { if Finger.isDown { Finger.isDown = false } }
    }
}
#endif
