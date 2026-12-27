import SwiftUI

/// Inside a computer: its picture, a way out, and a keyboard.
struct SessionView: View {
    let session: RemoteSession, isCovered: Bool
    @State private var isTyping = false
    @State private var full = CGRect.zero
    @State private var free = CGRect.zero
    @AppStorage(ClipboardSync.setting) private var clipboard = true

    var body: some View {
        GeometryReader { space in
            // A phone on its side has no height to spare, but black at both ends of the picture.
            let onSide = space.size.height < 500 && space.size.width > space.size.height
            ZStack {
                Color.black.ignoresSafeArea()
                RemoteScreen(session: session, isCovered: isCovered).environment(\.isEnabled, true).ignoresSafeArea()
                VStack(spacing: 0) {
                    if !onSide { bar(wide: space.size.width > 600) }
                    Color.clear.allowsHitTesting(false).onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { full = $0; place() }
                }
                .ignoresSafeArea(.keyboard).ignoresSafeArea(.container, edges: .bottom)
                VStack(spacing: 0) {
                    Color.clear.allowsHitTesting(false).onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { free = $0; place() }
                    if isTyping { KeyRow(session: session, sharesClipboard: clipboard) { setTyping(false) }.transition(.move(edge: .bottom).combined(with: .opacity)) }
                }
                .ignoresSafeArea(.container, edges: isTyping ? [] : .bottom)
                if onSide, !isTyping {
                    HStack(alignment: .bottom) {
                        round("Leave", "xmark") { session.leave() }
                        Spacer()
                        VStack(spacing: 4) {
                            SendFiles(files: session.files) { disc("square.and.arrow.up") }
                            round("Keyboard", "keyboard") { setTyping(true) }
                        }
                    }
                    .padding(.horizontal, 6).frame(maxHeight: .infinity, alignment: .bottom)
                }
                if !session.files.isQuiet {
                    FileStatus(files: session.files).padding(.horizontal, 16).frame(minHeight: 36).background(Theme.panel, in: .capsule).shadow(color: Theme.shadow, radius: 18, y: 8)
                        .padding(.horizontal, 16).padding(.top, onSide ? 8 : 56).frame(maxHeight: .infinity, alignment: .top).transition(.opacity.combined(with: .offset(y: -8)))
                }
            }
        }
        .animation(.easeOut(duration: 0.25), value: session.files.isQuiet)
        // The app switcher closes the keyboard.
        .onChange(of: TypingPause.now.isOn) { _, isOn in if isOn, isTyping { setTyping(false) } }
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
        ZStack {
            VStack(spacing: 0) {
                Text(session.name).font(.system(size: Theme.bar, weight: .semibold)).lineLimit(1)
                // No room beside the buttons.
                if !wide { SlowConnection(session: session) }
            }
            .padding(.horizontal, 90)
            HStack(spacing: 0) {
                Button("Leave") { session.leave() }
                Spacer()
                if wide { SlowConnection(session: session).padding(.trailing, 8) }
                SendFiles(files: session.files) { Image(systemName: "square.and.arrow.up").font(.system(size: 18)) }
                Button { setTyping(!isTyping) } label: { Image(systemName: isTyping ? "keyboard.chevron.compact.down" : "keyboard").font(.system(size: 18)) }.accessibilityLabel("Keyboard")
            }
            .buttonStyle(QuietButton(inBar: true))
        }
        .padding(.horizontal, 6).frame(minHeight: 48).background { Theme.base.ignoresSafeArea(edges: [.top, .horizontal]) }
    }

    private func round(_ label: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { disc(icon) }.buttonStyle(.plain).accessibilityLabel(label)
    }
    private func disc(_ icon: String) -> some View {
        Image(systemName: icon).font(.system(size: 16, weight: .medium)).foregroundStyle(.white.opacity(0.85)).frame(width: 40, height: 40).background(.white.opacity(0.14), in: .circle).frame(width: 44, height: 44).contentShape(.circle)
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
