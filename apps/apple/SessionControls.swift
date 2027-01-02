import RemoteKit
import SwiftUI

/// What lies over the open computer's picture, and how close that is. While something does, all presses and keys are for Tiptop.
@MainActor @Observable
final class SessionControls {
    private(set) var isOpen = false
    private(set) var tips: Tips.Kind?
    /// The panel of the shortcuts, as one sees it. It is open while their key is held. After a choice it is lit for a moment, and then it fades.
    enum Panel { case gone, open, lit, fading }
    private(set) var panel = Panel.gone
    /// Which tile lights up.
    private(set) var lit: Character?
    /// Something can be chosen in it.
    var isListing: Bool { panel == .open }
    /// It goes, but its key is still held. Until it is gone nothing gets through to the other computer.
    private(set) var isLeaving = false
    /// Nothing else is open. It goes with its key, so nobody may take the keys away from the screen meanwhile.
    var isOnlyListing: Bool { !isOpen && tips == nil && (isListing || isLeaving) }
    /// Its names and signs. They don't change any more once something was chosen.
    var listed: [Shortcut] { panel == .open ? shortcuts?() ?? [] : kept }
    @ObservationIgnored private var kept: [Shortcut] = []
    @ObservationIgnored private var going: Task<Void, Never>?
    @ObservationIgnored var panelWent: (() -> Void)?
    /// What our letters do now. The session's view says so. It holds the session, so the end of that empties it.
    @ObservationIgnored var shortcuts: (() -> [Shortcut])?
    /// 1 shows all of the picture. The screen says so whenever it changes.
    var zoom: Double = 1 { didSet { if !ZoomSteps.isFit(zoom) { used?(.zoom) } } }
    /// Which parts of Tiptop the person uses, for the weekly report. Never with what.
    @ObservationIgnored var used: ((WeeklyNote.Use) -> Void)?
    /// Nothing of the picture is hidden above. Only then the pointer pushes the bar and not the picture.
    var isAtTop = true
    /// In full screen, while the bar lies over the picture.
    @ObservationIgnored var hasBarAbove = false
    /// The screen hears it at once, before the next key or press comes.
    @ObservationIgnored var changed: (() -> Void)?

    /// On glass: whether a finger moves the pointer, or is one. For this device.
    static let mouse = "fingerIsMouse"
    static var isMouse: Bool { UserDefaults.standard.bool(forKey: mouse) }

    var cover: KeyGate.Cover { tips != nil ? .tips : isOpen || isListing || isLeaving ? .asks : .none }

    /// What a keyboard can reach in the controls, in the order they stand there.
    enum Stop: Hashable { case display(Int), zoomOut, fit, zoomIn, alt, tile(Int), leave }
    /// The one with the ring. Ours and not the system's, which reaches buttons only where somebody switched that on.
    private var ring = FocusRing<Stop>()
    var focus: Stop? { ring.now }
    /// What a press on each does. The controls say so while they are open. It holds the session, so closing them empties it.
    @ObservationIgnored var stops: [(stop: Stop, press: () -> Void)] = []

    private func set(_ open: Bool, _ kind: Tips.Kind?, _ stop: Stop? = nil, list: Bool = false) {
        guard open != isOpen || kind != tips || list != isListing else { return }
        let wasListing = isListing
        (isOpen, tips, ring) = (open, kind, FocusRing(stop))
        if list { going?.cancel(); (panel, lit, isLeaving, kept) = (.open, nil, false, []) } else if wasListing { leave() }
        if !open { stops = []; pressDisplay = nil }
        changed?()
        choiceChanged?(open || panel != .gone)
    }

    /// Its key is still held, unless `keepKeys` says otherwise.
    private func leave(lit letter: Character? = nil) {
        kept = listed
        let shows = kept.contains { $0.letter == letter && !$0.leadsAway }
        (panel, lit, isLeaving) = (shows ? .lit : .fading, letter, true)
        going?.cancel()
        going = Task { [weak self] in
            if shows {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                self?.panel = .fading
            }
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled { self?.dropPanel() }
        }
    }
    /// Something in it was chosen, and happens right after this. A tenth display has no key.
    func light(_ letter: Character?) {
        guard isListing else { return }
        leave(lit: letter)
        changed?()
    }
    /// Whether other keys still have to wait for the end of it.
    func keepKeys(_ on: Bool) {
        guard isLeaving != on, !on || panel == .lit || panel == .fading else { return }
        isLeaving = on
        changed?()
    }
    /// Gone, without a fade.
    func dropPanel() {
        guard panel != .gone else { return }
        going?.cancel()
        (panel, lit, kept) = (.gone, nil, [])
        choiceChanged?(isOpen)
        panelWent?()
    }

    /// "Slow connection" hangs below the small controls, for a moment.
    var saysSlow = false
    /// Whether the displays can be chosen now, so that their small pictures are wanted.
    @ObservationIgnored var choiceChanged: ((Bool) -> Void)?
    func open() { set(true, nil) }
    /// So that Return is the way out. The ring says it.
    func openByKeyboard() { set(true, nil, .leave) }
    /// Tab, and with shift back.
    func moveFocus(back: Bool) { ring.move(back: back, through: stops.map(\.stop)) }
    /// 1 to 9 while they are open.
    @ObservationIgnored var pressDisplay: ((Character) -> Void)?
    /// Where the shapes of the displays stand, for the arrow keys. The controls say so as well.
    @ObservationIgnored var shapes: [CGRect] = []
    /// From one display to its neighbour.
    func moveFocus(_ way: DeskShapes.Way) {
        if case .display(let place) = focus, let next = DeskShapes.neighbour(of: place, way, in: shapes) { ring = FocusRing(.display(next)) }
    }
    /// Return or the space bar. Nothing without a ring.
    func pressFocus() { stops.first { $0.stop == focus }?.press() }
    func close() { set(false, tips, list: isListing) }
    func closeTips() { set(isOpen, nil, list: isListing) }
    /// It takes the place of whatever is there.
    func openList() { set(false, nil, list: true) }
    func closeList() { if isListing { set(false, nil) } }
    func closeAll() { set(false, nil) }
    func toggle() { isOpen ? close() : open() }

    func show(_ kind: Tips.Kind) { UserDefaults.standard.set(true, forKey: kind.setting); set(false, kind) }
    #if DEBUG
    private static var shownInDemo: Set<Tips.Kind> = []
    #endif
    /// The first time on this device.
    func showOnce(_ kind: Tips.Kind) {
        guard cover == .none else { return }
        #if DEBUG
        // Not in the pictures of the demo. TIPTOP_TIPS=1 shows them there too.
        let demo = ProcessInfo.processInfo.environment
        if demo["TIPTOP_DEMO"] != nil { if demo["TIPTOP_TIPS"] != nil, Self.shownInDemo.insert(kind).inserted { show(kind) }; return }
        #endif
        guard !UserDefaults.standard.bool(forKey: kind.setting) else { return }
        show(kind)
    }
}

// MARK: The icon

/// Opens the controls, and says where it stands so that they can hang from it.
struct ControlsButton<Sign: View>: View {
    let session: RemoteSession
    @Binding var frame: CGRect
    @ViewBuilder let sign: Sign
    @AccessibilityFocusState private var isRead: Bool

    var body: some View {
        Button { session.controls.toggle() } label: { sign }
            .buttonStyle(.plain).accessibilityLabel(session.files.offers.isNew ? "Controls, files to save" : "Controls").accessibilityFocused($isRead).says("Controls", "C")
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
            .onChange(of: session.controls.isOpen) { if !session.controls.isOpen { isRead = true } }
    }
}

/// The icon as it stands in the bar.
struct ControlsSign: View {
    let session: RemoteSession
    @State private var over = false
    var body: some View {
        BarSign(icon: "slider.horizontal.3", isOn: session.controls.isOpen || over)
            .overlay(alignment: .topTrailing) { FilesDot(session: session, ring: Theme.base).padding(2) }.onHover { over = $0 }
    }
}
/// An icon in the bar.
struct BarSign: View {
    let icon: String, isOn: Bool
    #if os(macOS)
    private static let size: CGFloat = 15, side: CGFloat = 28
    #else
    private static let size: CGFloat = 18, side = Theme.tap
    #endif
    var body: some View {
        Image(systemName: icon).font(.system(size: Self.size)).foregroundStyle(isOn ? Theme.text : Theme.soft).padding(.horizontal, 8).frame(minWidth: Self.side, minHeight: Self.side)
            .background(isOn ? Theme.fill : .clear, in: .rect(cornerRadius: Theme.corner.inner)).contentShape(.rect)
    }
}

/// On the icon while there are files that nobody saved yet.
struct FilesDot: View {
    let session: RemoteSession, ring: Color
    var size: CGFloat = 8
    var body: some View {
        ZStack { if session.files.offers.isNew { Circle().fill(Theme.accent).frame(width: size, height: size).background { Circle().fill(ring).padding(-2) }.transition(.opacity) } }
            .animation(Theme.quick, value: session.files.offers.isNew)
    }
}

// MARK: The controls

/// The controls over the picture, while they are open.
struct ControlsLayer: View {
    let session: RemoteSession
    /// Of the icon, in the window.
    let icon: CGRect
    /// Where the bar ends, or the one button that stands for it, in the window.
    let bar: CGFloat
    /// Where no bar says it.
    var name: String?
    /// On a phone on its side: beside the icon, and wide instead of high.
    var isOnSide = false
    var setZoom: ((Double) -> Void)?
    var showsAlt = true
    let tiles: [Tile]
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        GeometryReader { space in
            if session.controls.isOpen {
                let room = space.frame(in: .global)
                Hanging(icon: icon.offsetBy(dx: -room.minX, dy: -room.minY), bar: bar - room.minY, width: isOnSide ? 580 : Controls.width, isBeside: isOnSide) {
                    Controls(session: session, name: name, setZoom: setZoom, showsAlt: showsAlt, tiles: tiles, columns: Theme.isHuge ? 1 : isOnSide ? 4 : 2, isOnSide: isOnSide && !Theme.isHuge).environment(\.layoutDirection, direction)
                }
                // Where the icon stands is measured from the left.
                .environment(\.layoutDirection, .leftToRight).transition(.opacity)
            }
        }
        .animation(Theme.quick, value: session.controls.isOpen)
    }
}

/// Hangs the controls 8 below the bar with their icon, or puts them beside it, and never beyond the edges of the room there is.
private struct Hanging: Layout {
    let icon: CGRect, bar: CGFloat, width: CGFloat, isBeside: Bool
    private static let margin: CGFloat = 12

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let margin = Self.margin, isOnRight = icon.midX > bounds.width / 2
        // Dragged to the middle it has no room beside it.
        let beside = (isOnRight ? icon.minX : bounds.width - icon.maxX) - 8 - margin, isBeside = isBeside && beside >= 480
        let wide = min(width, isBeside ? beside : bounds.width - 2 * margin)
        let top = isBeside ? margin : bar + 8, most = max(0, bounds.height - top - margin)
        for subview in subviews {
            let high = min(most, subview.sizeThatFits(.init(width: wide, height: most)).height)
            let x: CGFloat = if isBeside { isOnRight ? icon.minX - 8 - wide : icon.maxX + 8 }
                // On a phone in the middle.
                else if bounds.width < 500 { (bounds.width - wide) / 2 }
                else { max(margin, min(bounds.width - margin - wide, icon.midX - wide / 2)) }
            let y = isBeside ? max(top, min(bounds.height - margin - high, icon.midY - high / 2)) : top
            subview.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + y), proposal: .init(width: wide, height: high))
        }
    }
}

extension View {
    /// 2 wide and 3 outside, on what the next Return presses.
    /// Without a corner it is a capsule.
    func ring(_ isOn: Bool, _ corner: CGFloat? = nil) -> some View {
        overlay {
            if isOn {
                ZStack {
                    if let corner { RoundedRectangle(cornerRadius: corner + 5).strokeBorder(Theme.accent, lineWidth: 2) } else { Capsule(style: .circular).strokeBorder(Theme.accent, lineWidth: 2) }
                }
                .padding(-5).allowsHitTesting(false)
            }
        }
    }
}

/// Everything one can do with an open computer besides using it.
private struct Controls: View {
    let session: RemoteSession, name: String?, setZoom: ((Double) -> Void)?, showsAlt: Bool, tiles: [Tile], columns: Int, isOnSide: Bool
    @AppStorage(KeySwap.setting) private var altIsCommand = false
    private var controls: SessionControls { session.controls }
    @AccessibilityFocusState private var isRead: Bool

    #if os(macOS)
    static let width: CGFloat = 300, row: CGFloat = 44
    #else
    static let width: CGFloat = 320, row: CGFloat = 52
    #endif

    var body: some View {
        // Always as it stands now. Closing takes it away again.
        let _ = { if controls.isOpen { controls.stops = stops; controls.pressDisplay = { [session] digit in session.displayShortcuts.first { $0.letter == digit }?.press() }; controls.shapes = DeskShapes.places(session.displays.choice, width: Self.width - 32, height: 96, least: DisplayShapes.least) } }()
        VStack(spacing: 0) {
            FadingScroll {
                VStack(spacing: 0) {
                    if let name {
                        VStack(spacing: 0) { Text(name).fontWeight(.semibold).lineLimit(Theme.lines(1)).accessibilityAddTraits(.isHeader); SlowConnection(session: session) }.padding(.top, 10).padding(.bottom, 6)
                    }
                    #if os(iOS)
                    if isOnSide { HStack(alignment: .top, spacing: 12) { DisplayShapes(session: session, isInRow: true).padding(.top, 4); hands } } else { shapes; hands }
                    Line()
                    #else
                    if !session.displays.choice.isEmpty { shapes.padding(.bottom, 8); Line() }
                    #endif
                    if let setZoom { ZoomRow(zoom: controls.zoom, focus: controls.focus, set: setZoom); Line() }
                    if showsAlt { alt; Line() }
                    VStack(spacing: 8) {
                        ForEach(Array(stride(from: 0, to: tiles.count, by: columns)), id: \.self) { first in
                            // As high as the highest beside it.
                            HStack(spacing: 8) { ForEach(first..<min(first + columns, tiles.count), id: \.self) { tiles[$0].ring(controls.focus == .tile($0), Theme.corner.field) } }.fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 12)
                }
                .padding(.horizontal, 16).font(.system(size: Theme.body)).foregroundStyle(Theme.text).accessibilityFocused($isRead)
            }
            // Return presses it only while it has the ring. Else somebody who still types for the other computer would leave.
            Button { session.leave() } label: { Text("Leave").frame(maxWidth: .infinity) }.buttonStyle(MainButton()).says("Leave", "L").ring(controls.focus == .leave).padding(.horizontal, 16)
        }
        .padding(.top, 8).padding(.bottom, 16)
        .background { RoundedRectangle(cornerRadius: Theme.corner.card).fill(Theme.panel).shadow(color: Theme.shadow, radius: 45, y: 20) }
        .overlay { RoundedRectangle(cornerRadius: Theme.corner.card).strokeBorder(Theme.line).allowsHitTesting(false) }
        // A press between two things in it isn't one outside.
        .contentShape(.rect(cornerRadius: Theme.corner.card)).onTapGesture {}
        .accessibilityElement(children: .contain).accessibilityLabel("Controls").accessibilityAddTraits(.isModal).accessibilityAction(.escape) { controls.close() }
        .onAppear { isRead = true }
    }

    private var focusedDisplay: Int? { if case .display(let place) = controls.focus { place } else { nil } }
    @ViewBuilder private var shapes: some View {
        if !session.displays.choice.isEmpty { DisplayShapes(session: session, focus: focusedDisplay).padding(.top, 8).padding(.bottom, 8) }
    }

    private var stops: [(stop: SessionControls.Stop, press: () -> Void)] {
        var all: [(stop: SessionControls.Stop, press: () -> Void)] = []
        let displays = session.displays.choice
        // One stop for all of them: the arrow keys go on from there.
        if let place = focusedDisplay ?? displays.firstIndex(where: { $0.id == session.displays.shown }) ?? displays.indices.first, displays.indices.contains(place) {
            all.append((.display(place), { session.show(displays[place].id) }))
        }
        if let setZoom {
            if let less = ZoomSteps.further(than: controls.zoom) { all.append((.zoomOut, { setZoom(less) })) }
            all.append((.fit, { setZoom(1) }))
            if let more = ZoomSteps.closer(than: controls.zoom) { all.append((.zoomIn, { setZoom(more) })) }
        }
        if showsAlt { all.append((.alt, { altIsCommand.toggle() })) }
        for (place, tile) in tiles.enumerated() where !tile.isOff { all.append((.tile(place), tile.action)) }
        return all + [(.leave, session.leave)]
    }

    #if os(iOS)
    @AppStorage(SessionControls.mouse) private var isMouse = false
    private var hands: some View {
        VStack(spacing: 8) {
            Choice([(false, "Touch"), (true, "Mouse")], $isMouse, isWide: true)
            Text(isMouse ? "Your finger moves the pointer" : "Tap where you want to click").font(.system(size: Theme.small)).foregroundStyle(Theme.soft).multilineTextAlignment(.center)
        }
        .padding(.top, 8).padding(.bottom, 12)
    }
    #endif
    private var alt: some View {
        Beside(spacing: 8, alignment: .leading) {
            Text("Alt works as Command").frame(maxWidth: Theme.isHuge ? nil : .infinity, alignment: .leading)
            Switch("Alt works as Command", $altIsCommand).ring(controls.focus == .alt)
        }
        .padding(.vertical, 4).frame(maxWidth: .infinity, minHeight: Self.row, alignment: .leading)
        .accessibilityRepresentation { Toggle("Alt works as Command", isOn: $altIsCommand) }
    }
}

private struct ZoomRow: View {
    let zoom: Double, focus: SessionControls.Stop?, set: (Double) -> Void
    private var isFit: Bool { ZoomSteps.isFit(zoom) }
    private var percent: Int { ZoomSteps.percent(zoom) }
    #if os(macOS)
    private static let side: CGFloat = 28
    #else
    private static let side = Theme.tap
    #endif

    var body: some View {
        Beside(spacing: 8, alignment: .leading) {
            Text("Zoom").frame(maxWidth: Theme.isHuge ? nil : .infinity, alignment: .leading)
            HStack(spacing: 0) {
                step("minus", ZoomSteps.further(than: zoom)).ring(focus == .zoomOut, Theme.corner.field)
                Button { set(1) } label: { Text(isFit ? "Fit" : "\(percent)\u{A0}%").monospacedDigit().fontWeight(.medium).lineLimit(1).frame(minWidth: 66, minHeight: Self.side).contentShape(.rect) }.buttonStyle(.plain).ring(focus == .fit, Theme.corner.field)
                step("plus", ZoomSteps.closer(than: zoom)).ring(focus == .zoomIn, Theme.corner.field)
            }
        }
        .padding(.vertical, 4).frame(maxWidth: .infinity, minHeight: Controls.row, alignment: .leading)
        .accessibilityElement(children: .ignore).accessibilityLabel("Zoom").accessibilityValue(isFit ? "Fit" : "\(percent) percent")
        .accessibilityAdjustableAction { way in
            if let next = way == .increment ? ZoomSteps.closer(than: zoom) : ZoomSteps.further(than: zoom) { set(next) }
        }
    }
    private func step(_ icon: String, _ next: Double?) -> some View {
        Button { if let next { set(next) } } label: {
            Image(systemName: icon).font(.system(size: 14, weight: .medium)).frame(width: Self.side, height: Self.side).background(Theme.fill, in: .rect(cornerRadius: Theme.corner.field)).contentShape(.rect)
        }
        .buttonStyle(.plain).disabled(next == nil).opacity(next == nil ? 0.35 : 1).buttonRepeatBehavior(.enabled)
    }
}

/// One of the things at the bottom of the controls.
struct Tile: View {
    let name: String, icon: String
    var note = "", spoken: String?, hasNews = false, isOff = false
    /// Our letter for it.
    var letter: Character?
    let action: () -> Void
    #if os(macOS)
    private static let height: CGFloat = 52
    #else
    private static let height: CGFloat = 60
    #endif
    var body: some View {
        if let letter { button.says(letter == "G" ? "Get files" : name, letter) } else { button }
    }
    private var button: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 17)).frame(height: 20)
                VStack(spacing: 1) {
                    Text(name).fontWeight(hasNews ? .semibold : .medium)
                    if !note.isEmpty { Text(note).foregroundStyle(hasNews ? Theme.accent : Theme.soft).truncationMode(.middle) }
                }
                .font(.system(size: Theme.small)).lineLimit(Theme.isHuge ? 2 : 1).multilineTextAlignment(.center)
            }
            .foregroundStyle(hasNews ? Theme.accent : Theme.text).padding(.vertical, 8).padding(.horizontal, 4).frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: .infinity)
            .background(Theme.fill, in: .rect(cornerRadius: Theme.corner.field)).contentShape(.rect)
        }
        .buttonStyle(.plain).disabled(isOff).opacity(isOff ? 0.35 : 1).accessibilityLabel(spoken ?? (note.isEmpty ? name : "\(name), \(note)"))
    }

    /// Both ways for files. `send` lets the person choose.
    @MainActor static func files(_ session: RemoteSession, send: @escaping () -> Void) -> [Tile] {
        let files = session.files, controls = session.controls
        let get: Tile = if let copied = files.offers.now {
            Tile(name: copied.count > 1 ? "Get \(copied.count) files" : "Get 1 file", icon: "square.and.arrow.down", note: copied.count > 1 ? "\(copied.name) …" : copied.name,
                        spoken: "Get \(copied.count) file\(copied.count > 1 ? "s" : ""), \(copied.name)" + (copied.count > 1 ? " and \(copied.count - 1) more" : ""), hasNews: true, isOff: files.isSaving, letter: "G") { controls.close(); files.get() }
        } else {
            Tile(name: "Get files", icon: "square.and.arrow.down", note: "from \(files.computer)", isOff: files.isSaving, letter: "G") { controls.close(); files.get() }
        }
        return [Tile(name: "Send files", icon: "square.and.arrow.up", note: "to \(files.computer)", isOff: files.isSending, letter: "S") { controls.close(); send() }, get]
    }
}

extension Tile {
    /// The same two by our letters.
    @MainActor static func shortcuts(_ session: RemoteSession, send: @escaping () -> Void) -> [Shortcut] {
        zip(files(session, send: send), [("S", "Send files"), ("G", "Get files")] as [(Character, String)]).map { Shortcut(letter: $1.0, name: $1.1, icon: $0.icon, isOff: $0.isOff, leadsAway: $1.0 == "S", press: $0.action) }
    }
}

// MARK: Tips

/// What fingers do, on a card over the picture, which one still recognises. The first press starts, and says nothing to the other computer.
struct Tips: View {
    enum Kind {
        case touch, mouse, zoom
        /// Whether they were shown on this device.
        var setting: String { switch self { case .touch: "tips.touch"; case .mouse: "tips.mouse"; case .zoom: "tips.zoom" } }
        fileprivate func title(_ key: ShortcutKey) -> String { switch self { case .touch: "Touch"; case .mouse: "Mouse"; case .zoom: key == .off ? "Zoom" : "Tips" } }
        fileprivate func all(_ key: ShortcutKey) -> [(sign: TipSign, does: String, what: String)] {
            var all = fixed
            if self == .zoom, let sign = TipSign.shortcuts(key) { all += [(sign, "Hold", "Shortcuts"), (sign, "Hold and press L", "Leave")] }
            return all
        }
        private var fixed: [(sign: TipSign, does: String, what: String)] {
            switch self {
            case .touch: [(.tap, "Tap", "Click"), (.hold, "Hold", "Right click"), (.slide, "Slide", "Drag"), (.slideTwo, "Slide two fingers", "Scroll"), (.pinch, "Pinch", "Zoom")]
            case .mouse: [(.move, "Slide", "Move the pointer"), (.tap, "Tap", "Click"), (.tapTwo, "Tap with two", "Right click"), (.holdSlide, "Hold, then slide", "Drag"), (.slideTwo, "Slide two fingers", "Scroll"), (.pinch, "Pinch", "Zoom")]
            case .zoom: [(.pinch, "Pinch on the trackpad", "Zoom"), (.command, "Hold and scroll", "Zoom"), (.wheel, "Hold the wheel and drag", "Move the picture")]
            }
        }
    }
    let kind: Kind, columns: Int
    /// The card stays this far away from the top, where the one button stands.
    var top: CGFloat = 0
    let close: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var isSolid
    @Environment(\.colorSchemeContrast) private var contrast
    @AccessibilityFocusState private var isRead: Bool

    #if os(macOS)
    private static let gap: CGFloat = 20, between: CGFloat = 8, start = "Click anywhere to start"
    #else
    private static let gap: CGFloat = 28, between: CGFloat = 14, start = "Tap anywhere to start"
    #endif

    var body: some View {
        let isSolid = isSolid || contrast == .increased, shape = RoundedRectangle(cornerRadius: Theme.corner.card), gap = columns > 2 ? 12 : Self.gap
        ZStack {
            // A press on it goes to the screen below, which closes the tips and keeps the press for itself.
            Theme.base.opacity(isSolid ? 0.94 : 0.35).ignoresSafeArea().allowsHitTesting(false)
            Clear(top: top) { ViewThatFits(in: .horizontal) { card(gap).fixedSize(horizontal: true, vertical: false); card(gap) }
                .padding(columns > 2 ? 16 : 24)
                .background { shape.fill(Theme.panel).shadow(color: Theme.shadow, radius: 18, y: 8) }
                .contentShape(shape).onTapGesture(perform: close).padding(12) }
        }
        .foregroundStyle(Theme.text)
        // Not modal: Leave and the controls work through them.
        .accessibilityElement(children: .contain).accessibilityAction(.escape, close)
        .onAppear { isRead = true }
    }

    private func card(_ gap: CGFloat) -> some View { WithShortcutKey { lines($0.wrappedValue, gap) } }
    private func lines(_ key: ShortcutKey, _ gap: CGFloat) -> some View {
        VStack(spacing: gap) {
            FadingScroll {
                VStack(spacing: gap) {
                    Text(kind.title(key)).font(.system(size: Theme.title, weight: .semibold)).accessibilityAddTraits(.isHeader).accessibilityFocused($isRead)
                    Grid(alignment: .leading, horizontalSpacing: 32, verticalSpacing: Self.between) {
                        let all = kind.all(key), columns = Theme.isHuge ? 1 : columns
                        ForEach(Array(stride(from: 0, to: all.count, by: columns)), id: \.self) { first in
                            GridRow { ForEach(first..<min(first + columns, all.count), id: \.self) { tip(all[$0]) } }
                        }
                    }
                }
            }
            Button(Self.start, action: close).buttonStyle(MainButton())
        }
    }
    private func tip(_ tip: (sign: TipSign, does: String, what: String)) -> some View {
        HStack(spacing: 16) {
            tip.sign.frame(width: 72, height: 52)
            VStack(alignment: .leading, spacing: 0) {
                Text(tip.does).fontWeight(.semibold)
                Text(tip.what)
            }
            .font(.system(size: Theme.body))
        }
        .accessibilityElement(children: .ignore).accessibilityLabel([tip.sign.spoken, tip.does, tip.what].compactMap { $0 }.joined(separator: ", "))
    }
}

/// In the middle, or further down when something stands at the top.
private struct Clear: Layout {
    let top: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            let size = subview.sizeThatFits(.init(width: bounds.width, height: bounds.height - top))
            subview.place(at: CGPoint(x: bounds.midX, y: bounds.minY + max(top, (bounds.height - size.height) / 2)), anchor: .top, proposal: .init(size))
        }
    }
}

/// Fingertips and arrows, on a ground of 72 x 52. They don't turn round from right to left, because fingers don't.
struct TipSign: View {
    private enum Part { case finger(CGFloat, CGFloat), ring(CGFloat, CGFloat, CGFloat), line([[CGPoint]]), dots(CGPoint, CGPoint), key(String, CGFloat, wide: CGFloat = 34), mouse, pointer(CGPoint, CGFloat) }
    private let parts: [Part]
    /// Only where the words don't say it: which keys.
    let spoken: String?
    private init(_ parts: Part..., spoken: String? = nil) { self.parts = parts; self.spoken = spoken }
    private static func points(_ all: (CGFloat, CGFloat)...) -> [CGPoint] { all.map { CGPoint(x: $0.0, y: $0.1) } }

    /// The usual arrow, 20 high.
    static let arrow = Path { $0.addLines(points((0, 0), (0, 15.5), (3.7, 12.2), (6.2, 17.9), (8.9, 16.7), (6.4, 11.2), (11.4, 10.9))); $0.closeSubpath() }

    static let tap = TipSign(.ring(36, 26, 14), .finger(36, 26))
    static let hold = TipSign(.ring(36, 26, 20), .ring(36, 26, 14), .finger(36, 26))
    static let slide = TipSign(.finger(20, 26), .line([points((33, 26), (53, 26)), points((47, 20), (53, 26), (47, 32))]))
    static let slideTwo = TipSign(.finger(27, 26), .finger(45, 26), .line([points((36, 15), (36, 5)), points((32.5, 8.5), (36, 5), (39.5, 8.5)), points((36, 37), (36, 47)), points((32.5, 43.5), (36, 47), (39.5, 43.5))]))
    static let pinch = TipSign(.finger(24, 36), .finger(48, 16), .line([points((15, 43), (9, 48)), points((9, 42), (9, 48), (15, 48)), points((57, 9), (63, 4)), points((57, 4), (63, 4), (63, 10))]))
    static let command = TipSign(.key("⌘", 19), spoken: "Command")
    /// The one that counts.
    static func shortcuts(_ key: ShortcutKey) -> TipSign? { key.name.map { TipSign(.key($0, 0, wide: 72), spoken: key.spoken) } }
    static let wheel = TipSign(.mouse, .line([points((46, 26), (60, 26)), points((54, 20), (60, 26), (54, 32))]))
    static let move = TipSign(.finger(18, 34), .dots(CGPoint(x: 28, y: 30), CGPoint(x: 38, y: 24)), .pointer(CGPoint(x: 45, y: 12), 1.25))
    static let tapTwo = TipSign(.finger(27, 26), .finger(45, 26), .ring(27, 26, 12.5), .ring(45, 26, 12.5))
    static let holdSlide = TipSign(.finger(20, 26), .ring(20, 26, 14), .line([points((40, 26), (56, 26)), points((50, 20), (56, 26), (50, 32))]))

    var body: some View {
        Canvas { canvas, _ in
            func circle(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> Path { Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius)) }
            for part in parts {
                switch part {
                case .finger(let x, let y):
                    canvas.fill(circle(x, y, 8), with: .color(Theme.accent))
                    canvas.fill(circle(x, y, 3.4), with: .color(Theme.panel))
                case .ring(let x, let y, let radius): canvas.stroke(circle(x, y, radius), with: .color(Theme.accent.opacity(0.55)), lineWidth: 1.6)
                case .key(let name, let x, let wide):
                    let cap = CGRect(x: x, y: 12, width: wide, height: 28)
                    canvas.stroke(Path(roundedRect: cap.insetBy(dx: 0.75, dy: 0.75), cornerRadius: 7.25), with: .color(Theme.text), lineWidth: 1.5)
                    canvas.draw(Text(name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text), at: CGPoint(x: cap.midX, y: cap.midY))
                case .mouse:
                    canvas.stroke(Path(roundedRect: CGRect(x: 12, y: 7, width: 26, height: 38), cornerRadius: 13), with: .color(Theme.text), lineWidth: 1.7)
                    canvas.fill(Path(roundedRect: CGRect(x: 22, y: 13, width: 6, height: 12), cornerRadius: 3), with: .color(Theme.accent))
                case .dots(let from, let to): canvas.stroke(Path { $0.addLines([from, to]) }, with: .color(Theme.text), style: .init(lineWidth: 1.7, lineCap: .round, dash: [1, 4]))
                case .pointer(let at, let size):
                    let arrow = Self.arrow.applying(.init(scaleX: size, y: size)).offsetBy(dx: at.x, dy: at.y)
                    canvas.stroke(arrow, with: .color(.white), style: .init(lineWidth: 3, lineJoin: .round))
                    canvas.fill(arrow, with: .color(Color(hex: 0x241D19)))
                case .line(let lines): for line in lines { canvas.stroke(Path { $0.addLines(line) }, with: .color(Theme.text), style: .init(lineWidth: 1.7, lineCap: .round, lineJoin: .round)) }
                }
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}
