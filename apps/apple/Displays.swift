import AVFoundation
import RemoteKit
import SwiftUI

/// The displays of the open computer. What counts and what may be sent says `SeenDisplays`.
@MainActor @Observable
final class SessionDisplays {
    /// Two or more, or none.
    private(set) var choice: [Display] = []
    /// In the picture on the screen.
    private(set) var shown: DisplayID?
    /// The one that is waited for, once that takes longer.
    private(set) var slowNumber: Int?
    private(set) var note: SeenDisplays.Note?

    /// Everything that is held down over there, before another display is asked for.
    @ObservationIgnored var letGo: (() -> Void)?
    @ObservationIgnored private var seen = SeenDisplays()
    @ObservationIgnored private let channel: SecureChannel
    @ObservationIgnored private var clock: Task<Void, Never>?
    private static let start = ContinuousClock.now
    private static func seconds(_ time: ContinuousClock.Instant = .now) -> Double { (time - start) / .seconds(1) }

    init(channel: SecureChannel) { self.channel = channel }
    func stop() { clock?.cancel(); letGo = nil }

    /// Only what is another one now, because keys come through here too.
    @discardableResult private func change<Answer>(_ how: (inout SeenDisplays) -> Answer) -> Answer {
        let answer = how(&seen), slow = seen.slowNumber(at: Self.seconds())
        if choice != seen.choice { choice = seen.choice }
        if shown != seen.shown { shown = seen.shown }
        if slowNumber != slow { slowNumber = slow }
        if note != seen.note { note = seen.note }
        return answer
    }

    func number(_ id: DisplayID?) -> Int? { seen.number(id) }

    // MARK: Changing

    func choose(_ id: DisplayID) {
        guard seen.number(id) != nil, id != seen.target else { return }
        // First, because what was said here is still typed here.
        letGo?()
        _ = change { $0.ask(id, at: Self.seconds()) }
        ask(id)
        clock?.cancel()
        clock = Task { [weak self] in
            while (try? await Task.sleep(for: .milliseconds(100))) != nil, let self, seen.wanted != nil { look() }
        }
    }
    func next() { if let next = seen.next { choose(next) } }
    private func ask(_ id: DisplayID) { try? channel.send(.showDisplay, json: ShowDisplay(id: id)) }
    private func look() {
        let piece = channel.lastPiece.map(Self.seconds)
        if let old = change({ $0.look(piece: piece, at: Self.seconds()) }) { ask(old) }
    }

    func receive(_ payload: Data) {
        guard let list = Displays.read(payload) else { return }
        if let old = change({ $0.listed(list.displays) }) { ask(old) }
    }
    func begun(_ id: DisplayID?) { change { $0.begun(id, at: Self.seconds()) } }
    /// Not the first one: that is where one begins.
    func isOther(_ id: DisplayID?) -> Bool { seen.shown != nil && id != seen.shown }
    func sees(_ id: DisplayID?) {
        guard change({ $0.sees(id) }), note == nil, let number = seen.number(id) else { return }
        AccessibilityNotification.Announcement("Display \(number)").post()
    }

    // MARK: Clicking and typing

    var acceptsPointer: Bool { seen.acceptsPointer }
    var said: DisplayID? { seen.said }
    func clicked(_ button: Int) { change { $0.clicked(button) } }
    func types(isRepeat: Bool = false) -> Bool { change { $0.types(isRepeat: isRepeat) } }
    func forgetNote() { change { $0.forgetNote() } }
}

extension RemoteSession {
    /// Whatever is open closes, and the press does nothing else.
    func show(_ id: DisplayID) { controls.closeAll(); displays.choose(id) }
    func showNextDisplay() { controls.closeAll(); displays.next() }

    /// D and the digits.
    var displayShortcuts: [Shortcut] {
        guard !displays.choice.isEmpty else { return [] }
        return [Shortcut(letter: "D", words: "Next display") { self.showNextDisplay() }]
            + zip("123456789", displays.choice).map { number, display in Shortcut(letter: number, words: "Display \(number)") { self.show(display.id) } }
    }
}

// MARK: The shapes

/// Which display one sees: the label, and one shape for each as they stand on the desk. Nothing with only one.
struct DisplayShapes: View {
    let session: RemoteSession
    var high: CGFloat = 96
    /// All equally big, for the column on a phone on its side.
    var isInRow = false
    /// The one with the ring, by its place in the list.
    var focus: Int?
    @Environment(\.accessibilityReduceMotion) private var still

    #if os(macOS)
    static let least = 28.0
    #else
    static let least = 44.0
    #endif

    var body: some View {
        let all = session.displays.choice
        if !all.isEmpty {
            VStack(alignment: .leading, spacing: isInRow ? 4 : 8) {
                Text("Displays").font(.system(size: Theme.small, weight: .medium)).foregroundStyle(Theme.soft).lineLimit(1).frame(minHeight: 20).accessibilityHidden(true)
                Desk(displays: all, high: high, isInRow: isInRow) {
                    ForEach(Array(all.enumerated()), id: \.element.id) { place, display in
                        DisplayShape(number: place + 1, isShown: display.id == session.displays.shown) { session.show(display.id) }
                            .ring(focus == place, Theme.corner.inner).zIndex(focus == place ? 1 : 0).accessibilitySortPriority(Double(-place))
                    }
                }
                // It is the real desk, in every language.
                .environment(\.layoutDirection, .leftToRight).frame(maxWidth: isInRow ? nil : .infinity)
            }
            .animation(still ? nil : Theme.quick, value: all)
            .accessibilityElement(children: .contain).accessibilityLabel("Displays")
        }
    }
}

private struct Desk: Layout {
    let displays: [Display], high: CGFloat, isInRow: Bool
    private func places(_ width: CGFloat?) -> [CGRect] {
        isInRow ? DeskShapes.rows(displays, width: DeskShapes.rowWidth(displays.count)) : DeskShapes.places(displays, width: width ?? 268, height: high, least: DisplayShapes.least)
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let places = places(proposal.width)
        return CGSize(width: places.map(\.maxX).max() ?? 0, height: places.map(\.maxY).max() ?? 0)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (place, subview) in zip(places(proposal.width), subviews) { subview.place(at: CGPoint(x: bounds.minX + place.minX, y: bounds.minY + place.minY), proposal: .init(place.size)) }
    }
}

private struct DisplayShape: View {
    let number: Int, isShown: Bool
    let press: () -> Void

    var body: some View {
        // The number grows with the text, up to where it still fits its spot.
        let spot = min(28, Theme.text(20)), shape = RoundedRectangle(cornerRadius: Theme.corner.inner)
        Button(action: press) {
            ZStack(alignment: .bottomLeading) {
                shape.fill(Theme.fill)
                if isShown {
                    shape.strokeBorder(Theme.accent, lineWidth: 2)
                    shape.inset(by: 2).strokeBorder(Theme.panel, lineWidth: 1)
                }
                Text(number, format: .number).font(.system(size: Theme.text(13, atMost: 18), weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    .frame(width: spot, height: spot).background(Theme.panel, in: .circle).overlay { Circle().strokeBorder(Theme.line) }.padding(5)
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(number == 1 ? "Display 1, main" : "Display \(number)").accessibilityAddTraits(isShown ? .isSelected : [])
    }
}

// MARK: The button

/// To the next display, before the icon of the controls. The same look.
struct NextDisplaySign: View {
    static let icon = "rectangle.on.rectangle"
    @State private var over = false
    var body: some View { BarSign(icon: Self.icon, isOn: over).onHover { over = $0 } }
}

struct NextDisplayButton<Sign: View>: View {
    let session: RemoteSession
    @ViewBuilder let sign: Sign
    var body: some View {
        if !session.displays.choice.isEmpty {
            Button { session.showNextDisplay() } label: { sign }.buttonStyle(.plain).accessibilityLabel("Next display").says("Next display", "D", always: true)
        }
    }
}

/// What stands at the start of the bar, the computer's name, and its buttons. The name is in the middle of the bar. When it has no room there because
/// of the button for the next display, it stands in the middle of what is left, and only then it is cut.
struct BarRow: Layout {
    /// Beside the name while it stays in the middle whatever happens.
    let side: CGFloat
    let moves: Bool
    /// How much is taken at the start, when that is less than what stands there could use.
    var taken: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.replacingUnspecifiedDimensions().width, height: subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let end = subviews[2].sizeThatFits(.init(width: bounds.width, height: bounds.height)), start = subviews[0].sizeThatFits(.init(width: max(0, bounds.width - end.width), height: bounds.height))
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: .init(start))
        subviews[2].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: .init(end))
        let whole = subviews[1].sizeThatFits(.unspecified).width, left = bounds.minX + (taken ?? start.width) + 8, right = bounds.maxX - end.width - 8
        let isInTheMiddle = !moves || bounds.midX - whole / 2 >= left && bounds.midX + whole / 2 <= right
        subviews[1].place(at: CGPoint(x: isInTheMiddle ? bounds.midX : (left + right) / 2, y: bounds.midY), anchor: .center,
                          proposal: .init(width: moves && !isInTheMiddle ? max(0, right - left) : bounds.width - 2 * side, height: bounds.height))
    }
}

// MARK: Messages

/// What there is to say about the displays, below the bar or the round button.
struct DisplayNote: View {
    let displays: SessionDisplays
    @Environment(\.accessibilityVoiceOverEnabled) private var speaks

    #if os(macOS)
    private static let clickFirst = "Click where you want to type"
    #else
    private static let clickFirst = "Tap where you want to type"
    #endif
    private func words(_ note: SeenDisplays.Note) -> String {
        switch note { case .cannotShow(let number): "Can’t show Display \(number)"; case .disconnected(let number): "Display \(number) was disconnected"; case .clickFirst: Self.clickFirst }
    }

    var body: some View {
        ZStack {
            if let note = displays.note {
                Button { displays.forgetNote() } label: {
                    HStack(spacing: 12) {
                        Text(words(note)).fixedSize(horizontal: false, vertical: true)
                        // It doesn't go by itself.
                        if note.seconds == nil { Image(systemName: "xmark").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.soft).accessibilityHidden(true) }
                    }
                    .font(.system(size: Theme.small)).foregroundStyle(Theme.text).multilineTextAlignment(.center)
                    .padding(.horizontal, 20).padding(.vertical, 12).frame(minHeight: Theme.tap).background(Theme.panel, in: .rect(cornerRadius: Theme.corner.group)).contentShape(.rect(cornerRadius: Theme.corner.group))
                }
                .buttonStyle(.plain).shadow(color: Theme.shadow, radius: 18, y: 8).frame(maxWidth: 420).transition(.opacity).id(note)
            }
        }
        .animation(Theme.quick, value: displays.note)
        .task(id: [displays.note.map { AnyHashable($0) }, AnyHashable(speaks)]) {
            guard let note = displays.note, !speaks, let seconds = note.seconds, (try? await Task.sleep(for: .seconds(seconds))) != nil else { return }
            displays.forgetNote()
        }
        .onChange(of: displays.note) {
            guard let note = displays.note else { return }
            var words = AttributedString(words(note))
            words.accessibilitySpeechAnnouncementPriority = .high
            AccessibilityNotification.Announcement(words).post()
        }
    }
}

/// In the middle of the old picture, when the next one takes longer.
struct SlowDisplay: View {
    let displays: SessionDisplays
    var body: some View {
        ZStack {
            if let number = displays.slowNumber {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Display \(number)…").font(.system(size: Theme.small)).foregroundStyle(Theme.text).lineLimit(1)
                }
                .padding(.horizontal, 20).padding(.vertical, 12).background(Theme.panel, in: .rect(cornerRadius: Theme.corner.group)).shadow(color: Theme.shadow, radius: 18, y: 8)
                .accessibilityElement(children: .combine).transition(.opacity)
            }
        }
        .animation(Theme.quick, value: displays.slowNumber).allowsHitTesting(false)
    }
}

// MARK: From one picture to the next

/// Shows the new layer once there is something in it to see, and lets the old one fade out below it.
@MainActor
final class PictureTurn {
    private let new: AVSampleBufferDisplayLayer
    private var waiting: Task<Void, Never>?

    init(from old: AVSampleBufferDisplayLayer, to new: AVSampleBufferDisplayLayer, at place: CGRect, done: @escaping () -> Void) {
        self.new = new
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        (new.frame, new.opacity) = (place, 0)
        CATransaction.commit()
        waiting = Task {
            // Decoding takes a moment. Whatever happens, not for long.
            for _ in 0..<50 where !Self.hasPicture(new) { if (try? await Task.sleep(for: .milliseconds(10))) == nil { return } }
            guard !Task.isCancelled else { return }
            done()
            CATransaction.begin()
            CATransaction.setAnimationDuration(Self.isStill ? 0.2 : 0.25)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            CATransaction.setCompletionBlock { MainActor.assumeIsolated { old.removeFromSuperlayer() } }
            (new.opacity, old.opacity) = (1, 0)
            CATransaction.commit()
        }
    }
    /// Another one comes instead.
    func stop() { waiting?.cancel(); new.removeFromSuperlayer() }

    private static func hasPicture(_ layer: AVSampleBufferDisplayLayer) -> Bool {
        if #available(macOS 14.4, iOS 17.4, *) { layer.isReadyForDisplay } else { true }
    }
    private static var isStill: Bool {
        #if os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        UIAccessibility.isReduceMotionEnabled
        #endif
    }
}
