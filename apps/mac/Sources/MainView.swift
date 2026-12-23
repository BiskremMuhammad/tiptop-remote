import RemoteKit
import SwiftUI

struct MainView: View {
    enum Page { case home, look, settings }
    @Environment(AppModel.self) private var model
    @AppStorage("appearance") private var appearance = "auto"
    @State private var page = Page.home
    @State private var signingIn = false

    var body: some View {
        ZStack {
            Backdrop()
            HomeView(viewer: model.viewer, host: model.host, account: model.account, page: $page) { signingIn = true }
                .opacity(page == .settings ? 0 : 1).allowsHitTesting(page != .settings)
            if page == .settings {
                SettingsView(model: model, signIn: { signingIn = true }) { page = .home }.transition(.opacity.combined(with: .scale(scale: 1.015)))
            }
            PairingCards(viewer: model.viewer, host: model.host)
            if let account = model.account { AccountCards(account: account, signingIn: $signingIn) }
        }
        .animation(.easeOut(duration: 0.3), value: page)
        .foregroundStyle(Theme.text)
        .font(.system(size: 15))
        .frame(minWidth: 820, minHeight: 600)
        .preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
        .onAppear { [weak model] in model?.host.needsWindow = { [weak model] in model?.showWindow?() } }
    }
}

// MARK: Home

private struct HomeView: View {
    let viewer: ViewerService
    let host: HostService
    let account: AccountService?
    @Binding var page: MainView.Page
    let signIn: () -> Void
    @State private var chosen: String?
    @State private var turn = TurnPlayer()
    @State private var inside = false        // the camera has gone into the screen
    @State private var uncovered = false     // the live picture is showing
    @Environment(\.accessibilityReduceMotion) private var still

    private var index: Int { viewer.devices.firstIndex { $0.id == chosen } ?? viewer.devices.firstIndex { $0.isPaired && $0.isReachable } ?? 0 }
    private var device: ViewerService.Device? { viewer.devices.isEmpty ? nil : viewer.devices[index] }
    private var busy: Bool { viewer.opening != nil || viewer.session != nil || inside }

    var body: some View {
        GeometryReader { space in
            let size = space.size
            ZStack {
                stage(size)
                VStack(spacing: 0) {
                    Spacer()
                    if busy { OpeningPanel(viewer: viewer, name: device?.name ?? "").transition(.opacity.combined(with: .offset(y: 10))) }
                    else if page == .home { info.transition(.opacity.combined(with: .offset(y: -8))) }
                }
                .padding(.bottom, 40).frame(width: size.width)
                .opacity(inside ? 0 : 1)

                if page == .look, let device {
                    VStack { Spacer(); LookPicker(device: device) { viewer.setLook($0, for: device) } done: { page = .home } }
                        .padding(.bottom, 20).transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if let session = viewer.session { SessionView(session: session).opacity(uncovered ? 1 : 0) }
            }
            .animation(Theme.settle, value: page)
            .animation(Theme.settle, value: viewer.opening)
            .animation(Theme.settle, value: index)
        }
        .ignoresSafeArea()
        .overlay(alignment: .topTrailing) {
            if !busy {
                HStack(spacing: 4) {
                    if device != nil { Button("Change look") { page = page == .look ? .home : .look } }
                    Button("Settings") { page = .settings }
                }
                .buttonStyle(QuietButton()).padding(.trailing, 12).padding(.top, 8).ignoresSafeArea()
            }
        }
        .onChange(of: viewer.opening) { _, now in
            guard let device else { return }
            if now == device.id { page = .home; turn.face(device.look, still: still) }
            else if now == nil, viewer.session == nil { turn.goBack() }
        }
        .onChange(of: viewer.session == nil) { _, gone in gone ? comeOut() : goIn() }
        .task(id: viewer.session?.hasPicture) { if viewer.session?.hasPicture == true { await uncover() } }
    }

    private func goIn() {
        Task {
            await turn.finished()
            guard viewer.session != nil else { return }
            withAnimation(still ? nil : Theme.dive) { inside = true }
        }
    }
    private func uncover() async {
        while !inside { try? await Task.sleep(for: .milliseconds(30)); if Task.isCancelled { return } }
        try? await Task.sleep(for: .milliseconds(still ? 0 : 520))
        if viewer.session != nil { withAnimation(.easeOut(duration: 0.35)) { uncovered = true } }
    }
    private func comeOut() {
        uncovered = false
        withAnimation(still ? nil : Theme.dive) { inside = false }
        turn.goBack()
    }

    // MARK: Devices on stage

    private func stage(_ size: CGSize) -> some View {
        let room = CGSize(width: size.width, height: size.height - 176)
        let width = min(size.width * 0.62, room.height * 1.28), box = CGSize(width: width, height: width * 0.8)
        let center = CGPoint(x: size.width / 2, y: room.height / 2 + box.height * 0.04)
        let screen = DeviceArt.screen(device?.look ?? .fallback)
        let target = CGPoint(x: center.x + (screen.midX - 0.5) * box.width, y: center.y + (screen.midY - 0.5) * box.height)
        let zoom = inside ? max(size.width / (screen.width * box.width), size.height / (screen.height * box.height)) : 1

        return ZStack {
            ForEach(Array(viewer.devices.enumerated()), id: \.element.id) { i, item in
                let place = i - index, front = place == 0
                Button { chosen = item.id } label: {
                    DevicePicture(image: front ? turn.image(for: item.look) : DeviceArt.still(item.look))
                        .frame(width: box.width, height: box.height).contentShape(.rect)
                }
                    .buttonStyle(StillButton()).allowsHitTesting(abs(place) == 1 && !busy && page == .home)
                    .accessibilityLabel(item.name).accessibilityHidden(front || abs(place) > 1)
                    .scaleEffect(front ? (page == .look ? 0.72 : 1) : 0.36)
                    .opacity(front ? 1 : abs(place) == 1 && !busy && page == .home ? 0.62 : 0)
                    .position(x: center.x + (front ? 0 : CGFloat(place) * box.width * 0.6), y: center.y + (front ? (page == .look ? -box.height * 0.12 : 0) : box.height * 0.1))
                    .zIndex(front ? 1 : 0)
            }
            if viewer.devices.isEmpty {
                DevicePicture(image: DeviceArt.still(DeviceLook("desktop-studio-ceramic")!)).frame(width: box.width, height: box.height).position(center).opacity(0.45).accessibilityHidden(true)
            }
        }
        .frame(width: size.width, height: size.height)
        .scaleEffect(zoom, anchor: UnitPoint(x: target.x / size.width, y: target.y / size.height))
        .offset(x: inside ? size.width / 2 - target.x : 0, y: inside ? size.height / 2 - target.y : 0)
        .background {
            // The arrow keys move along the row.
            Button("Previous computer") { step(-1) }.keyboardShortcut(.leftArrow, modifiers: []).hidden()
            Button("Next computer") { step(1) }.keyboardShortcut(.rightArrow, modifiers: []).hidden()
        }
    }

    private func step(_ by: Int) {
        if !busy, page == .home, viewer.devices.indices.contains(index + by) { chosen = viewer.devices[index + by].id }
    }

    // MARK: Name and button

    @ViewBuilder private var info: some View {
        VStack(spacing: 0) {
            if let problem = viewer.problem {
                Text(problem).font(.system(size: 13)).foregroundStyle(Theme.accent).multilineTextAlignment(.center).frame(maxWidth: 420).padding(.bottom, 10)
            }
            if let device {
                Text(device.name).font(.system(size: 28, weight: .semibold)).lineLimit(1)
                Text(!device.isReachable ? (account?.phase == .active ? "Offline" : "Not on this network") : !device.isPaired ? "New" : device.endpoint == nil ? "Ready, over the internet" : "Ready").foregroundStyle(Theme.soft).padding(.top, 3).padding(.bottom, 18)
                Button(device.isPaired ? "Open" : "Pair") { chosen = device.id; viewer.open(device) }
                    .buttonStyle(MainButton()).disabled(!device.isReachable).keyboardShortcut(.defaultAction)
            } else {
                Text("No computers yet").font(.system(size: 28, weight: .semibold))
                Text(emptyHelp).foregroundStyle(Theme.soft).multilineTextAlignment(.center).frame(maxWidth: 460).padding(.top, 3).padding(.bottom, 18)
                if let account, account.phase != .active { Button("Sign in", action: signIn).buttonStyle(MainButton()) }
                else if !host.isOn { Button("Settings") { page = .settings }.buttonStyle(MainButton()) }
            }
        }
        .padding(.horizontal, 24)
    }

    private var emptyHelp: String {
        switch account?.phase {
        case nil: host.isOn ? "This Mac is ready to be opened. Go to your other Mac and click Pair there."
            : "Want to open this Mac from another one? Turn it on in Settings.\nWant to open another Mac? Do the same on that Mac."
        case .active: host.isOn ? "This Mac is ready. Sign in on your other devices to open it from there."
            : "On the computer you want to open, sign in and turn on\n“Let my devices open this Mac” in Settings."
        default: "Sign in on each of your devices. They find each other by themselves."
        }
    }
}

/// No press effect: the picture itself moves.
private struct StillButton: ButtonStyle { func makeBody(configuration: Configuration) -> some View { configuration.label } }

private struct DevicePicture: View {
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

/// Plays the device turning to face you, and back.
@MainActor @Observable
final class TurnPlayer {
    private var frames: [CGImage] = []
    private var look: DeviceLook?
    private var frame = 0
    @ObservationIgnored private var playing: Task<Void, Never>?

    func image(for look: DeviceLook) -> CGImage? { look == self.look && frames.indices.contains(frame) ? frames[frame] : DeviceArt.still(look) }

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

// MARK: Touch ID and PIN

private struct OpeningPanel: View {
    let viewer: ViewerService
    let name: String

    var body: some View {
        VStack(spacing: 6) {
            switch viewer.stage {
            case .pin(let question):
                Text(title(question)).fontWeight(.semibold).multilineTextAlignment(.center)
                PINField(label: "Your PIN") { viewer.answerPIN(.pin($0)) }.padding(.vertical, 6)
                HStack(spacing: 0) {
                    Button("Use Touch ID") { viewer.answerPIN(.biometric) }
                    Button("Cancel") { viewer.cancel() }.keyboardShortcut(.cancelAction)
                }
            case .biometric where viewer.codeCheck == nil:
                Image(systemName: "touchid").font(.system(size: 46, weight: .thin)).foregroundStyle(Theme.soft).accessibilityHidden(true)
                Text("Touch ID to open \(name)").fontWeight(.semibold).padding(.top, 4)
                HStack(spacing: 0) {
                    if viewer.hasPIN { Button("Use PIN instead") { viewer.usePIN() } }
                    Button("Cancel") { viewer.cancel() }.keyboardShortcut(.cancelAction)
                }
            default:
                ProgressView().controlSize(.small)
                Button("Cancel") { viewer.cancel() }.keyboardShortcut(.cancelAction).padding(.top, 4)
            }
        }
        .buttonStyle(LinkButton())
        .opacity(viewer.session == nil ? 1 : 0)
    }

    private func title(_ question: PINQuestion) -> String {
        switch question {
        case .first: "Enter your PIN"
        case .wrong(let left):
            left == 1 ? "Wrong PIN. 1 try left." : "Wrong PIN. \(left) tries left."
        }
    }
}

// MARK: Pairing

private struct PairingCards: View {
    let viewer: ViewerService
    let host: HostService

    var body: some View {
        ZStack {
            if let check = viewer.codeCheck {
                card("Does \(check.hostName) show this code?", check.code, no: "No", yes: "Yes, pair") { viewer.answerCode($0) }
            } else if let request = host.request {
                card("Let \(request.deviceName) open this Mac?", request.code, note: "Only if it shows the same code.", no: "Don’t allow", yes: "Allow") { $0 ? host.allow() : host.reply(false) }
            }
        }
        .animation(Theme.settle, value: viewer.codeCheck?.code).animation(Theme.settle, value: host.request?.code)
    }

    private func card(_ title: String, _ code: String, note: String = "", no: String, yes: String, answer: @escaping (Bool) -> Void) -> some View {
        Card(title, note) {
            CodeText(code: code)
            Button(yes) { answer(true) }.buttonStyle(MainButton())
            Button(no) { answer(false) }.buttonStyle(LinkButton()).keyboardShortcut(.cancelAction)
        }
    }
}

// MARK: Inside a device

private struct SessionView: View {
    let session: RemoteSession
    @State private var isFull = false
    @State private var showsBar = false

    var body: some View {
        ZStack(alignment: .top) {
            Color.black
            RemoteScreen(session: session).padding(.top, isFull ? 0 : 40)
            if !isFull || showsBar { bar.transition(.move(edge: .top)) }
        }
        .onContinuousHover { phase in
            guard isFull, case .active(let point) = phase else { return }
            // Pushing against the top edge shows the bar, so the other computer's own menu bar stays reachable.
            if point.y < 2 { withAnimation(.easeOut(duration: 0.2)) { showsBar = true } }
            else if point.y > 80, showsBar { withAnimation(.easeOut(duration: 0.2)) { showsBar = false } }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { if $0.object as? NSWindow === session.screen.window { isFull = true; showsBar = false } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { if $0.object as? NSWindow === session.screen.window { isFull = false } }
        .onAppear { isFull = session.screen.window?.styleMask.contains(.fullScreen) ?? false }
        .ignoresSafeArea()
    }

    private var bar: some View {
        ZStack {
            Text(session.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
            HStack(spacing: 4) {
                Spacer()
                Text(session.status).font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.soft).padding(.trailing, 6)
                if isFull { Button("Exit full screen") { session.screen.window?.toggleFullScreen(nil) } }
                Button("Leave") { session.leave() }
            }
            .buttonStyle(QuietButton()).padding(.trailing, 10)
        }
        .frame(height: 40).background(Theme.base)
    }
}
