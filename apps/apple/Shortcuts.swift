import RemoteKit
import SwiftUI

/// Something that one of our letters does while a computer is open. Exactly what its button does.
struct Shortcut: Identifiable {
    let letter: Character
    /// On its tile. 1 to 9 choose a display and stand on its picture instead.
    var name = "", icon = ""
    var isOff = false
    /// Something else comes in its place, so the panel goes without showing the light.
    var leadsAway = false
    let press: () -> Void
    var id: Character { letter }
}

/// The key that one holds for them. For this device.
enum ShortcutKey: String {
    case option, command, off
    static let setting = "shortcutKey"
    /// What the person chose, else what fits the keyboard.
    @MainActor static var now: ShortcutKey { now(UserDefaults.standard.string(forKey: setting).flatMap(ShortcutKey.init)) }
    @MainActor static func now(_ chosen: ShortcutKey?) -> ShortcutKey {
        if let chosen, choices.contains(where: { $0.0 == chosen }) { return chosen }
        #if os(macOS)
        return KeyboardLayout.needsOption ? .command : .option
        #else
        return .option
        #endif
    }

    var usage: UInt16? { switch self { case .option: OwnKey.rightOption; case .command: OwnKey.rightCommand; case .off: nil } }
    /// In the middle of a line.
    var name: String? { switch self { case .option: "right ⌥"; case .command: "right ⌘"; case .off: nil } }
    var spoken: String? { switch self { case .option: "Right Option"; case .command: "Right Command"; case .off: nil } }
    #if os(macOS)
    static let choices: [(ShortcutKey, String)] = [(.option, "Right ⌥"), (.command, "Right ⌘"), (.off, "Off")]
    #else
    /// Holding ⌘ brings up the iPad's own list of shortcuts.
    static let choices: [(ShortcutKey, String)] = [(.option, "Right ⌥"), (.off, "Off")]
    #endif
}

/// Shows the key that counts, and shows it anew when somebody chooses another one or another keyboard.
struct WithShortcutKey<Content: View>: View {
    @ViewBuilder let content: (Binding<ShortcutKey>) -> Content
    @AppStorage(ShortcutKey.setting) private var chosen: ShortcutKey?
    @State private var changes = 0
    var body: some View {
        let _ = changes
        let shown = content(Binding { ShortcutKey.now(chosen) } set: { chosen = $0 })
        #if os(macOS)
        shown.onReceive(DistributedNotificationCenter.default().publisher(for: KeyboardLayout.changed).receive(on: DispatchQueue.main)) { _ in changes += 1 }
        #else
        shown
        #endif
    }
}

/// Between a connected keyboard and the other computer: takes our key and our letters out, and shows the list. The screen asks it first about every key.
@MainActor
final class Shortcuts {
    #if os(macOS)
    private var key = OwnKey(letters: "DSGFCL")
    #else
    /// On a German keyboard right Option and L write @, and iOS doesn't say what a keyboard writes. Nobody may leave by typing.
    private var key = OwnKey(letters: "DSGMCL", onlyInList: "L")
    #endif
    private var clock: Timer?
    private let controls: SessionControls
    /// Our key, to the other computer.
    var send: ((UInt16, Bool) -> Void)?
    /// How things stand, when no key says it.
    var now: (() -> OwnKey.Now)?

    init(_ controls: SessionControls) {
        self.controls = controls
        controls.panelWent = { [weak self] in self?.key.gone(); self?.act([]) }
    }

    /// Down here, and the other computer doesn't know.
    var hidden: UInt16? { key.hidden }
    var held: UInt16? { key.down }

    /// Whether it was ours. Else it is for whoever has the keys.
    func down(_ usage: UInt16, written: String?, isRepeat: Bool = false, _ now: OwnKey.Now) -> Bool {
        let all = controls.shortcuts?() ?? []
        let answer = key.down(usage, letter: OwnKey.letter(usage, written: written), isRepeat: isRepeat, now) { letter in all.contains { $0.letter == letter && !$0.isOff } }
        act(answer.acts)
        return answer.isOurs
    }
    func up(_ usage: UInt16, isCancelled: Bool = false, _ now: OwnKey.Now) -> Bool {
        let answer = key.up(usage, isCancelled: isCancelled, now)
        act(answer.acts)
        return answer.isOurs
    }
    /// Before a click or a scroll goes out.
    func clicked() { if key.hidden != nil, let now = now?() { act(key.clicked(now)) } }
    /// After the other computer let go of everything.
    func covered(byQuestion: Bool) { act(key.covered(byQuestion: byQuestion)) }
    /// The list went, whoever closed it.
    func listClosed() { key.closed(); act([]) }
    /// Nobody says any more what is let go. The other computer hears that from the screen. The panel is gone at once.
    func forget() { act(key.forget()); controls.dropPanel() }

    private func act(_ acts: [OwnKey.Act]) {
        for act in acts {
            switch act {
            case .send(let usage, let isDown): send?(usage, isDown)
            case .press(let letter):
                controls.closeTips()
                controls.shortcuts?().first { $0.letter == letter && !$0.isOff }?.press()
            case .light(let letter): controls.light(letter)
            case .list(let shows): if shows { controls.openList() } else { controls.closeList() }
            case .clock(let runs):
                clock?.invalidate()
                clock = runs ? .scheduledTimer(withTimeInterval: OwnKey.patience, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.waited() } } : nil
            }
        }
        controls.keepKeys(key.isLeaving)
    }
    private func waited() { clock = nil; if let now = now?() { act(key.waited(now)) } }
}

// MARK: The panel

/// Low in the picture, as long as the key is held: a tile for each action, and the displays as pictures. What is pressed lights up. That is only a picture,
/// nothing waits for it.
struct ShortcutLayer: View {
    let session: RemoteSession
    /// Nothing of it goes above or below these, in the window.
    var top: CGFloat = 0, bottom: CGFloat = .infinity
    /// A phone, where not all of it is ever in one row.
    var isPhone = false
    private var controls: SessionControls { session.controls }
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        GeometryReader { space in
            let room = space.frame(in: .global), isGone = controls.panel == .gone, above = max(0, top - room.minY) + 12
            // Above the edge of the whole window. A phone has something of its own there.
            let below = room.maxY > bottom ? room.maxY - bottom + 12 : isPhone ? 12 : max(0, 28 - space.safeAreaInsets.bottom)
            ZStack(alignment: .bottom) {
                Color.clear.allowsHitTesting(false)
                if !isGone {
                    ShortcutPanel(session: session, width: space.size.width - 24, isPhone: isPhone).padding(.top, above).padding(.bottom, below)
                        .transition(.asymmetric(insertion: still ? .opacity : .opacity.combined(with: .offset(y: 8)), removal: .identity))
                }
            }
            .animation(still ? .easeOut(duration: 0.2) : Theme.quick, value: isGone)
        }
    }
}

private struct ShortcutPanel: View {
    let session: RemoteSession, width: CGFloat, isPhone: Bool
    private var controls: SessionControls { session.controls }
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.layoutDirection) private var direction
    @AccessibilityFocusState private var isRead: Bool
    /// What it holds, where not all of it fits.
    @State private var inner: CGFloat?

    /// What stands together, by our letters.
    private static let groups = ["SG", "FMC", "L"]

    var body: some View {
        let all = controls.listed, displays = session.displays.choice, shape = RoundedRectangle(cornerRadius: Theme.corner.card)
        let switches = all.first { $0.letter == "D" }, groups = Self.groups.map { letters in all.filter { letters.contains($0.letter) } }.filter { !$0.isEmpty }
        let content = Places(shapes: displays.map { CGSize(width: $0.width, height: $0.height) }, hasSwitch: switches != nil, groups: groups.map(\.count), width: width, startsInTwo: isPhone, isRightToLeft: direction == .rightToLeft) {
            ForEach(Array(displays.enumerated()), id: \.element.id) { place, display in
                let key = place < 9 ? Character("\(place + 1)") : nil
                DisplayPicture(number: place + 1, picture: session.displays.pictures[display.id], isChosen: display.id == session.displays.target, isLit: key != nil && controls.lit == key) {
                    press(key) { session.show(display.id) }
                }
                .accessibilitySortPriority(Double(200 - place)).accessibilityFocused($isRead, equals: place == 0)
            }
            let tiles = (switches.map { [$0] } ?? []) + groups.flatMap { $0 }
            ForEach(Array(tiles.enumerated()), id: \.element.id) { place, shortcut in
                ShortcutTile(shortcut: shortcut, isLit: controls.lit == shortcut.letter) { press(shortcut.letter, shortcut.press) }
                    .environment(\.layoutDirection, direction).accessibilitySortPriority(Double(100 - place)).accessibilityFocused($isRead, equals: displays.isEmpty && place == 0)
            }
            // One before each group but the first. Those that aren't needed have no size.
            ForEach(0..<(groups.count + 1), id: \.self) { _ in Theme.line.accessibilityHidden(true) }
        }
        // Where the pictures stand is the same in every language.
        .environment(\.layoutDirection, .leftToRight)
        .animation(still ? .easeOut(duration: 0.2) : Theme.quick, value: [AnyHashable(all.map { "\($0.letter)\($0.name)\($0.isOff)" }), AnyHashable(displays.map(\.id))])

        ViewThatFits(in: .vertical) {
            content
            FadingScroll { content.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { inner = $0 } }.frame(maxWidth: inner)
        }
        .background { shape.fill(Theme.panel).shadow(color: Theme.shadow, radius: 45, y: 20) }
        .overlay { shape.strokeBorder(Theme.line).allowsHitTesting(false) }
        .opacity(controls.panel == .fading ? 0 : 1).animation(still ? .easeOut(duration: 0.2) : Theme.quick, value: controls.panel == .fading)
        // Also while it fades: a press on it, between two tiles too, is for nobody.
        .contentShape(shape).onTapGesture {}
        .accessibilityElement(children: .contain).accessibilityLabel("Shortcuts").accessibilityAddTraits(.isModal).accessibilityAction(.escape) { controls.closeList() }
        .accessibilityHidden(!controls.isListing)
        .onAppear { isRead = true }
    }

    private func press(_ key: Character?, _ act: () -> Void) {
        guard controls.isListing else { return }
        controls.light(key)
        act()
    }

    /// Asks `ShortcutRow`. First the pictures, then the tiles, then the lines.
    private struct Places: Layout {
        let shapes: [CGSize], hasSwitch: Bool, groups: [Int], width: CGFloat, startsInTwo: Bool, isRightToLeft: Bool
        private func row(_ subviews: Subviews) -> ShortcutRow {
            let tiles = subviews.dropFirst(shapes.count).prefix((hasSwitch ? 1 : 0) + groups.reduce(0, +)), sizes = tiles.map { tile in
                let size = tile.sizeThatFits(.unspecified)
                return CGSize(width: max(88, size.width + 2 * ShortcutRow.besideName), height: size.height)
            }
            var left = sizes[...]
            let switches = hasSwitch ? left.popFirst() : nil
            let all = groups.map { count in defer { left = left.dropFirst(count) }; return Array(left.prefix(count)) }
            return ShortcutRow(shapes: shapes, switches: switches, groups: all, width: width, startsInTwo: startsInTwo, isRightToLeft: isRightToLeft) { place, wide in
                tiles[tiles.startIndex + place].sizeThatFits(.init(width: wide, height: nil)).height
            }
        }
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { row(subviews).size }
        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            let row = row(subviews), places = row.pictures + (row.switches.map { [$0] } ?? []) + row.tiles + row.lines
            for (at, subview) in subviews.enumerated() {
                let place = at < places.count ? places[at] : .zero
                subview.place(at: CGPoint(x: bounds.minX + place.minX, y: bounds.minY + place.minY), proposal: .init(place.size))
            }
        }
    }
}

/// A key as it is printed: a letter or a number.
private struct KeyCap: View {
    let letter: String, ground: Color, color: Color
    var hasLine = false
    var body: some View {
        // It grows with the text, up to where it still fits on a picture.
        let side = Theme.text(24, atMost: 40), shape = RoundedRectangle(cornerRadius: 8)
        Text(letter).font(.system(size: min(Theme.small, 26), weight: .semibold)).foregroundStyle(color).lineLimit(1).frame(width: side, height: side).background(ground, in: shape)
            .overlay { if hasLine { shape.strokeBorder(Theme.line) } }
    }
}

private struct ShortcutTile: View {
    let shortcut: Shortcut, isLit: Bool
    let press: () -> Void
    @State private var over = false
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.corner.field), color = isLit ? Theme.panel : Theme.text
        Button(action: press) {
            VStack(spacing: 0) {
                Image(systemName: shortcut.icon).font(.system(size: 20)).frame(width: 26, height: 26)
                Spacer(minLength: 4)
                Text(shortcut.name).font(.system(size: Theme.small, weight: .medium)).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                KeyCap(letter: String(shortcut.letter), ground: isLit ? Theme.panel : Theme.fill, color: isLit ? Theme.accent : Theme.text)
            }
            .foregroundStyle(color).padding(.top, 14).padding(.bottom, 10).frame(maxWidth: .infinity, minHeight: 104, maxHeight: .infinity)
            .background(isLit ? Theme.accent : over && !shortcut.isOff ? Theme.fill : .clear, in: shape).contentShape(shape)
        }
        .buttonStyle(GivesWay()).disabled(shortcut.isOff).opacity(shortcut.isOff ? 0.35 : 1).onHover { over = $0 }
        // The light comes and goes without a fade.
        .animation(nil, value: isLit)
        .accessibilityLabel("\(String(shortcut.letter)), \(shortcut.name)")
    }
}

private struct DisplayPicture: View {
    let number: Int, picture: CGImage?, isChosen: Bool, isLit: Bool
    let press: () -> Void
    @State private var over = false
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.corner.inner)
        Button(action: press) {
            Theme.fill.overlay { if let picture { Image(decorative: picture, scale: 1).resizable().scaledToFill().transition(.opacity) } }
                .clipShape(shape).animation(Theme.quick, value: picture)
                .overlay { shape.strokeBorder(over ? Theme.soft : Theme.line) }
                .overlay(alignment: .bottomLeading) { KeyCap(letter: "\(number)", ground: isLit ? Theme.accent : Theme.panel, color: isLit ? Theme.panel : Theme.text, hasLine: true).padding(8) }
                // 2 free, then a line of 2.
                .overlay { if isChosen { RoundedRectangle(cornerRadius: Theme.corner.inner + 4).strokeBorder(Theme.accent, lineWidth: 2).padding(-4) } }
                .contentShape(shape)
        }
        .buttonStyle(GivesWay()).onHover { over = $0 }
        .animation(nil, value: [isChosen, isLit])
        .accessibilityLabel(number == 1 ? "Display 1, main" : "Display \(number)").accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

private struct GivesWay: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var still
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed && !still ? 0.97 : 1).animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

extension View {
    /// The mouse rests on a button: its shortcut too. Only a Mac shows that.
    /// `always`: its name also without one. `isOff`: nothing now, because it would cover something.
    func says(_ name: String, _ letter: Character, always: Bool = false, isOff: Bool = false) -> some View { modifier(Says(name: name, letter: letter, always: always, isOff: isOff)) }
}
private struct Says: ViewModifier {
    let name: String, letter: Character, always: Bool, isOff: Bool
    func body(content: Content) -> some View {
        #if os(macOS)
        WithShortcutKey { key in content.help(isOff ? "" : key.wrappedValue.name.map { "\(name), \($0) + \(String(letter))" } ?? (always ? name : "")) }
        #else
        content
        #endif
    }
}
