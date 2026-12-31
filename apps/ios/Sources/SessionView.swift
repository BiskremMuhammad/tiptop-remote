import GameController
import SwiftUI

/// Inside a computer: its picture, a way out, and a keyboard.
struct SessionView: View {
    let session: RemoteSession, isCovered: Bool
    /// The picture is there, and the way into it is over.
    let isThere: Bool
    @State private var isTyping = false
    @State private var full = CGRect.zero
    @State private var free = CGRect.zero
    @State private var icon = CGRect.zero
    @State private var sends = false
    @State private var hasKeyboard = false
    private var controls: SessionControls { session.controls }
    @AppStorage(ClipboardSync.setting) private var clipboard = true
    @AppStorage(SessionControls.mouse) private var isMouse = false
    @AppStorage(SmallControls.setting) private var isSmall = false
    /// Where the words below the one button end.
    @State private var below: CGFloat = 0

    var body: some View {
        GeometryReader { space in
            // A phone on its side has no height to spare, but black at both ends of the picture.
            let onSide = space.size.height < 500 && space.size.width > space.size.height, tips = isCovered ? nil : controls.tips
            // Without the bar a tablet's picture begins at the very top. A phone has its camera there.
            let isWide = space.size.width > 600, edges: Edge.Set = isSmall && isWide && !onSide ? [.top, .bottom] : .bottom
            ZStack {
                Color.black.ignoresSafeArea()
                RemoteScreen(session: session, isCovered: isCovered, isMouse: isMouse).environment(\.isEnabled, true).ignoresSafeArea()
                VStack(spacing: 0) {
                    if !onSide, !isSmall { bar(wide: isWide) }
                    Color.clear.allowsHitTesting(false).onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { full = $0; place() }
                        .overlay { if let tips { Tips(kind: tips, columns: onSide ? 3 : isWide ? 2 : 1, top: isSmall ? max(below, icon.maxY) - full.minY : 0) { controls.closeTips() }.transition(.opacity) } }
                }
                .ignoresSafeArea(.keyboard).ignoresSafeArea(.container, edges: edges)
                VStack(spacing: 0) {
                    Color.clear.allowsHitTesting(false).onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { free = $0; place() }
                    if isTyping { KeyRow(session: session, sharesClipboard: clipboard) { setTyping(false) }.transition(.move(edge: .bottom).combined(with: .opacity)) }
                }
                .ignoresSafeArea(.container, edges: isTyping ? edges.subtracting(.bottom) : edges)
                SlowDisplay(displays: session.displays)
                if onSide, !isTyping, !isSmall {
                    HStack(alignment: .bottom) {
                        round("Leave", "xmark") { session.leave() }
                        Spacer()
                        VStack(spacing: 4) {
                            NextDisplayButton(session: session) { disc(NextDisplaySign.icon) }
                            ControlsButton(session: session, frame: $icon) { disc("slider.horizontal.3").overlay(alignment: .topTrailing) { FilesDot(session: session, ring: Theme.raised, size: 10).offset(x: 1, y: -1) } }
                                .modifier(SendsFiles(files: session.files, chooses: $sends))
                            round("Keyboard", "keyboard") { setTyping(true) }
                        }
                    }
                    .padding(.horizontal, 6).frame(maxHeight: .infinity, alignment: .bottom)
                }
                if isSmall {
                    SmallMessages(session: session, icon: icon).ignoresSafeArea(.keyboard)
                    SmallButton(session: session, isOnSide: onSide, frame: $icon, below: $below, sends: $sends).ignoresSafeArea(.keyboard)
                } else {
                    VStack(spacing: 8) {
                        if !session.files.isQuiet {
                            FileStatus(files: session.files).padding(.horizontal, 16).frame(minHeight: 36).background(Theme.panel, in: .capsule).shadow(color: Theme.shadow, radius: 18, y: 8)
                                .transition(.opacity.combined(with: .offset(y: -8)))
                        }
                        DisplayNote(displays: session.displays)
                    }
                    .padding(.horizontal, 16).padding(.top, onSide ? 8 : 56).frame(maxHeight: .infinity, alignment: .top)
                }
                ShortcutLayer(session: session, top: isSmall ? icon.maxY : full.minY, bottom: isTyping ? free.maxY : .infinity, isPhone: UIDevice.current.userInterfaceIdiom == .phone)
                if !isCovered {
                    ControlsLayer(session: session, icon: icon, bar: isSmall ? icon.maxY : full.minY, name: isSmall && !onSide ? session.name : nil, isOnSide: onSide, setZoom: { session.screen.setZoom($0) }, showsAlt: hasKeyboard,
                                  tiles: Tile.files(session) { sends = true } + [
                                    Tile(name: "Keyboard", icon: "keyboard") { controls.close(); setTyping(true) },
                                    Tile(name: "Tips", icon: "lightbulb") { controls.show(isMouse ? .mouse : .touch) }])
                }
            }
            .animation(Theme.quick, value: tips)
        }
        .animation(.easeOut(duration: 0.25), value: session.files.isQuiet)
        // The app switcher closes the keyboard.
        .onChange(of: TypingPause.now.isOn) { _, isOn in if isOn, isTyping { setTyping(false) } }
        // What lies over the picture takes the room, and the keys.
        // Not the list of shortcuts: it goes with its key, and nothing may take the keys away from the screen meanwhile.
        .onChange(of: controls.cover != .none && !controls.isOnlyListing) { if $1, isTyping { setTyping(false) } }
        .onChange(of: isCovered) { if isCovered { controls.close(); controls.closeList() } }
        // Of the mouse as soon as it was chosen and the controls are closed. Closing also belongs to leaving, and then nothing comes any more.
        // Not over the keyboard or the question what to send, which may be what closed the controls.
        .task(id: [isThere && !isCovered, isMouse, controls.isOpen, controls.isOnlyListing, isTyping, sends]) { if isThere, !isCovered, !isTyping, !sends, !session.isOver { controls.showOnce(isMouse ? .mouse : .touch) } }
        .onAppear {
            hasKeyboard = GCKeyboard.coalesced != nil
            session.screen.keyboardWent = { setTyping(false) }
            controls.shortcuts = { [session, controls, sends = $sends, isMouse = $isMouse] in
                session.displayShortcuts + Tile.shortcuts(session) { sends.wrappedValue = true } + [
                    Shortcut(letter: "M", name: isMouse.wrappedValue ? "Use touch" : "Use mouse", icon: isMouse.wrappedValue ? "hand.tap" : "cursorarrow") { isMouse.wrappedValue.toggle() },
                    Shortcut(letter: "C", name: "Controls", icon: "slider.horizontal.3", leadsAway: true) { controls.toggle() },
                    Shortcut(letter: "L", name: "Leave", icon: "xmark", leadsAway: true) { session.leave() }]
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidConnect)) { _ in hasKeyboard = true }
        .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidDisconnect)) { _ in hasKeyboard = GCKeyboard.coalesced != nil }
        .statusBarHidden().persistentSystemOverlays(.hidden)
        // The other computer's Dock and menu bar are at the edges too.
        .defersSystemGestures(on: .all)
    }

    private func setTyping(_ on: Bool) {
        withAnimation(.easeOut(duration: 0.25)) { isTyping = on }
        session.screen.setTyping(on)
    }

    private func place() {
        guard full.width > 0, free.width > 0 else { return }
        session.screen.setRoom(full: full, free: CGRect(x: full.minX, y: full.minY, width: full.width, height: max(80, min(full.maxY, free.maxY) - full.minY)))
    }

    private func bar(wide: Bool) -> some View {
        BarRow(side: 90, moves: !session.displays.choice.isEmpty) {
            Button("Leave") { session.leave() }.buttonStyle(QuietButton(inBar: true))
            VStack(spacing: 0) {
                Text(session.name).font(.system(size: Theme.bar, weight: .semibold)).lineLimit(1)
                // No room beside the buttons.
                if !wide { SlowConnection(session: session) }
            }
            HStack(spacing: 0) {
                if wide { SlowConnection(session: session).padding(.trailing, 8) }
                NextDisplayButton(session: session) { NextDisplaySign() }
                ControlsButton(session: session, frame: $icon) { ControlsSign(session: session) }.modifier(SendsFiles(files: session.files, chooses: $sends))
                Button { setTyping(!isTyping) } label: { Image(systemName: isTyping ? "keyboard.chevron.compact.down" : "keyboard").font(.system(size: 18)) }.accessibilityLabel("Keyboard")
            }
            .buttonStyle(QuietButton(inBar: true))
        }
        .padding(.horizontal, 6).frame(minHeight: 48)
        .background { Theme.base.ignoresSafeArea(edges: [.top, .horizontal]).onTapGesture { controls.closeAll() } }
    }

    private func round(_ label: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { disc(icon) }.buttonStyle(.plain).accessibilityLabel(label)
    }
    private func disc(_ icon: String) -> some View {
        // A press at a corner is still for the button, not for the other computer.
        let isOnTips = controls.tips != nil && !isCovered
        return RoundSign(icon: icon, look: isOnTips ? .onTips : .usual).frame(width: SmallControls.tap, height: SmallControls.tap).contentShape(.rect)
    }
}

/// The keys a phone's keyboard doesn't have.
private struct KeyRow: View {
    let session: RemoteSession
    let sharesClipboard: Bool
    let hide: () -> Void
    private var keys: KeySender { session.screen.keys }

    var body: some View {
        HStack(spacing: 4) {
            key("Escape", 0x29) { Text("esc") }
            key("Tab", 0x2B) { Text("tab") }
            holding("Control", 0xE0) { Text("ctrl") }
            holding("Option", 0xE2) { Image(systemName: "option") }
            holding("Command", KeySender.command) { Image(systemName: "command") }
            key("Left", 0x50) { Image(systemName: "arrow.left") }
            key("Down", 0x51) { Image(systemName: "arrow.down") }
            key("Up", 0x52) { Image(systemName: "arrow.up") }
            key("Right", 0x4F) { Image(systemName: "arrow.right") }
            if sharesClipboard {
                // The system's button, so iOS knows the person meant it and doesn't ask again.
                PasteButton(payloadType: String.self) { texts in session.screen.paste(text: texts.first) }
                    .labelStyle(.iconOnly).buttonBorderShape(.capsule).tint(Theme.accent).frame(maxWidth: 48)
            }
            Button(action: hide) { cap { Image(systemName: "keyboard.chevron.compact.down") } }.buttonStyle(.plain).foregroundStyle(Theme.soft).accessibilityLabel("Hide keyboard")
        }
        .padding(.horizontal, 6).frame(maxWidth: 640).frame(maxWidth: .infinity).frame(height: 46).background { Theme.base.ignoresSafeArea(edges: [.horizontal, .bottom]) }
    }

    private func cap(on: Bool = false, @ViewBuilder _ label: () -> some View) -> some View {
        label().font(.system(size: 14, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(on ? Theme.buttonText : Theme.text)
            .frame(maxWidth: .infinity).frame(height: 36).background(on ? Theme.button : Theme.fill, in: .rect(cornerRadius: 9)).frame(height: 46).contentShape(.rect)
    }
    private func key(_ name: String, _ usage: UInt16, @ViewBuilder _ label: () -> some View) -> some View {
        Button { keys.tap(usage) } label: { cap(label) }.buttonStyle(.plain).buttonRepeatBehavior(.enabled).accessibilityLabel(name)
    }
    /// Stays down for the next key.
    private func holding(_ name: String, _ usage: UInt16, @ViewBuilder _ label: () -> some View) -> some View {
        let on = keys.held.contains(usage)
        return Button { keys.toggle(usage) } label: { cap(on: on, label) }.buttonStyle(.plain).accessibilityLabel(name).accessibilityAddTraits(on ? .isSelected : [])
    }
}
