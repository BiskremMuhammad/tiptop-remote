import RemoteKit
import SwiftUI

/// Something that one of our letters does while a computer is open. Exactly what its button does.
struct Shortcut: Identifiable {
    let letter: Character, words: String
    var isOff = false
    let press: () -> Void
    var id: Character { letter }
    /// 1 to 9 choose a display. They stand on the shapes, not in a row.
    var hasRow: Bool { !letter.isNumber }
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

    init(_ controls: SessionControls) { self.controls = controls }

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
    func listClosed() { act(key.closed()) }
    /// Nobody says any more what is let go. The other computer hears that from the screen.
    func forget() { act(key.forget()) }

    private func act(_ acts: [OwnKey.Act]) {
        for act in acts {
            switch act {
            case .send(let usage, let isDown): send?(usage, isDown)
            case .press(let letter):
                controls.closeTips()
                controls.shortcuts?().first { $0.letter == letter && !$0.isOff }?.press()
            case .list(let shows): if shows { controls.openList() } else { controls.closeList() }
            case .clock(let runs):
                clock?.invalidate()
                clock = runs ? .scheduledTimer(withTimeInterval: OwnKey.patience, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.waited() } } : nil
            }
        }
    }
    private func waited() { clock = nil; if let now = now?() { act(key.waited(now)) } }
}

// MARK: The list

/// In the middle of the picture, as long as the key is held. `shapes`: the displays, with their label, when there are two or more.
struct ShortcutList<Shapes: View>: View {
    let all: [Shortcut]
    /// A phone on its side.
    var isLow = false
    let close: () -> Void
    @ViewBuilder let shapes: Shapes
    @AccessibilityFocusState private var read: Character?

    #if os(macOS)
    private static var width: CGFloat { 300 }
    private static var row: CGFloat { 44 }
    #else
    private static var width: CGFloat { 320 }
    private static var row: CGFloat { 52 }
    #endif

    var body: some View {
        let rows = all.filter { $0.hasRow && !$0.isOff }, isWide = isLow && !Theme.isHuge, shape = RoundedRectangle(cornerRadius: Theme.corner.card)
        FadingScroll {
            VStack(alignment: .leading, spacing: 16) {
                shapes
                if isWide {
                    let half = (rows.count + 1) / 2
                    HStack(alignment: .top, spacing: 24) { column(rows.prefix(half)); column(rows.dropFirst(half)) }
                } else { column(rows[...]) }
            }
            .padding(.horizontal, 16)
        }
        .padding(.vertical, 16).frame(maxWidth: isWide ? 500 : Self.width)
        .background { shape.fill(Theme.panel).shadow(color: Theme.shadow, radius: 45, y: 20) }
        .overlay { shape.strokeBorder(Theme.line).allowsHitTesting(false) }
        // A press between two lines isn't one outside.
        .contentShape(shape).onTapGesture {}
        .accessibilityElement(children: .contain).accessibilityLabel("Shortcuts").accessibilityAddTraits(.isModal).accessibilityAction(.escape, close)
        .onAppear { read = all.first { $0.hasRow && !$0.isOff }?.letter }
        .padding(12)
    }

    private func column(_ rows: ArraySlice<Shortcut>) -> some View {
        VStack(spacing: 0) {
            ForEach(rows) { shortcut in
                if shortcut.id != rows.first?.id { Theme.line.frame(height: 1) }
                row(shortcut).accessibilityFocused($read, equals: shortcut.letter)
            }
        }
        .frame(maxWidth: .infinity)
    }
    private func row(_ shortcut: Shortcut) -> some View {
        Button { close(); shortcut.press() } label: {
            HStack(spacing: 14) {
                Text(String(shortcut.letter)).font(.system(size: Theme.small, weight: .semibold)).padding(.horizontal, 4).frame(minWidth: 30, minHeight: 30).background(Theme.fill, in: .rect(cornerRadius: Theme.corner.inner))
                Text(shortcut.words).font(.system(size: Theme.body)).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(Theme.text).padding(.vertical, 4).frame(minHeight: Self.row).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityLabel("\(String(shortcut.letter)), \(shortcut.words)")
    }
}

/// The list over the picture, while it shows.
struct ShortcutLayer: View {
    let session: RemoteSession
    private var controls: SessionControls { session.controls }
    var isLow = false
    var body: some View {
        ZStack { if controls.isListing { ShortcutList(all: controls.shortcuts?() ?? [], isLow: isLow) { controls.closeList() } shapes: { DisplayShapes(session: session, high: isLow ? 64 : 96) }.transition(.opacity) } }
            .animation(Theme.quick, value: controls.isListing)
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
