import AVFoundation
import RemoteKit
import SwiftUI

/// One computer centre stage, its name and one button. Swipe for the next one.
struct HomeView: View {
    let viewer: ViewerService
    let account: AccountService?
    @Binding var page: MainView.Page
    let signIn: () -> Void
    @State private var chosen: String?
    @State private var pull: CGFloat = 0     // how far the finger has moved the row, in computers
    @State private var turn = TurnPlayer()
    @State private var inside = false        // the camera has gone into the screen
    @State private var uncovered = false     // the live picture is showing
    @State private var renaming = false
    @Environment(\.accessibilityReduceMotion) private var still

    private var index: Int { viewer.devices.firstIndex { $0.id == chosen } ?? viewer.devices.firstIndex { $0.isPaired && $0.isReachable } ?? 0 }
    private var device: ViewerService.Device? { viewer.devices.isEmpty ? nil : viewer.devices[index] }
    private var busy: Bool { viewer.opening != nil || viewer.session != nil || inside }
    private var asksPIN: Bool { if viewer.opening != nil, case .pin = viewer.stage { true } else { false } }

    var body: some View {
        GeometryReader { space in
            let plan = Plan(space.size, space.safeAreaInsets, below: asksPIN ? 390 : page == .look ? 330 : 214)
            ZStack {
                stage(plan)
                Group {
                    if busy { OpeningPanel(viewer: viewer, name: device?.name ?? "").transition(.opacity.combined(with: .offset(y: 10))) }
                    else if page == .home { info.transition(.opacity.combined(with: .offset(y: -8))) }
                    else if page == .look, let device { LookPicker(device: device) { viewer.setLook($0, for: device) } done: { page = .home }.transition(.move(edge: .bottom).combined(with: .opacity)) }
                }
                .frame(width: plan.panel.width, height: plan.panel.height).position(x: plan.panel.midX, y: plan.panel.midY)
                .opacity(inside ? 0 : 1)

                if !busy {
                    HStack(spacing: 0) {
                        ThemeSwitch()
                        if device != nil { Button("Change look") { page = page == .look ? .home : .look } }
                        Button("Settings") { page = .settings }
                    }
                    .buttonStyle(QuietButton()).padding(.trailing, space.safeAreaInsets.trailing + 6).padding(.top, space.safeAreaInsets.top)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
            }
            .frame(width: plan.size.width, height: plan.size.height)
            .contentShape(.rect)
            .gesture(swipe(plan))
            .ignoresSafeArea()
            .animation(Theme.settle, value: page)
            .animation(Theme.settle, value: viewer.opening)
            .animation(Theme.settle, value: asksPIN)
        }
        .overlay { if let session = viewer.session { SessionView(session: session).opacity(uncovered ? 1 : 0) } }
        .onChange(of: viewer.opening) { _, now in
            guard let device else { return }
            if now == device.id { page = .home; turn.face(device.look, still: still) }
            else if now == nil, viewer.session == nil { turn.goBack() }
        }
        .onChange(of: device?.id) { renaming = false }
        .onChange(of: page) { renaming = false }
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

    // MARK: Computers on stage

    /// Where things go: the computer above its name, or beside it on a phone that lies on its side.
    private struct Plan {
        let size: CGSize, panel: CGRect, box: CGSize, center: CGPoint
        /// From one computer to the next.
        let step: CGFloat
        /// Where the live picture will be, so that going into the screen ends exactly there.
        let picture: CGRect
        let onSide: Bool

        init(_ space: CGSize, _ safe: EdgeInsets, below: CGFloat) {
            size = CGSize(width: space.width + safe.leading + safe.trailing, height: space.height + safe.top + safe.bottom)
            onSide = size.height < 500 && size.width > size.height
            let top = safe.top + (onSide ? 10 : 44)
            panel = onSide ? CGRect(x: size.width * 0.54, y: safe.top, width: size.width * 0.46 - safe.trailing - 12, height: size.height - safe.top - safe.bottom)
                : CGRect(x: 0, y: size.height - safe.bottom - below, width: size.width, height: below)
            let room = onSide ? CGRect(x: safe.leading, y: top, width: panel.minX - safe.leading, height: size.height - top - safe.bottom)
                : CGRect(x: 0, y: top, width: size.width, height: panel.minY - top)
            // The pictures have air around the computer, so on a phone they may be wider than the screen.
            let share: CGFloat = onSide ? 1.05 : size.width < 500 ? 1.16 : size.width > size.height ? 0.62 : 0.86
            let width = min(room.width * share, room.height * 1.28)
            box = CGSize(width: width, height: width * 0.8)
            center = CGPoint(x: room.midX, y: room.midY + box.height * 0.04)
            step = onSide ? room.width * 0.62 : size.width < 500 ? size.width * 0.56 : width * 0.6
            let screen = CGRect(x: safe.leading, y: onSide ? 0 : safe.top + 48, width: size.width - safe.leading - safe.trailing, height: size.height - (onSide ? 0 : safe.top + 48))
            picture = AVMakeRect(aspectRatio: CGSize(width: 16, height: 10), insideRect: screen)
        }
    }

    private func stage(_ plan: Plan) -> some View {
        let box = plan.box, center = plan.center, size = plan.size
        let screen = DeviceArt.screen(device?.look ?? .fallback)
        let target = CGPoint(x: center.x + (screen.midX - 0.5) * box.width, y: center.y + (screen.midY - 0.5) * box.height)
        let zoom = inside ? max(plan.picture.width / (screen.width * box.width), plan.picture.height / (screen.height * box.height)) : 1

        return ZStack {
            ForEach(Array(viewer.devices.enumerated()), id: \.element.id) { i, item in
                let place = CGFloat(i - index) + pull, near = max(0, 1 - abs(place)), front = i == index
                DevicePicture(image: front ? turn.image(for: item.look) : DeviceArt.still(item.look))
                    .frame(width: box.width, height: box.height)
                    .pressable(front ? turn.image(for: item.look) : nil, look: item.look, action: front && pull == 0 && !busy && !renaming && page == .home ? main(item).run : nil)
                    .scaleEffect(0.36 + 0.64 * near)
                    .opacity(front && busy ? 1 : busy || page != .home ? (front ? 1 : 0) : plan.onSide ? near : 0.62 * max(0, min(1, 2 - abs(place))) + 0.38 * near)   // on its side there is no room for the others
                    .position(x: center.x + place * plan.step, y: center.y + box.height * 0.1 * (1 - near))
                    .zIndex(near)
                    .accessibilityHidden(true)
            }
            if viewer.devices.isEmpty {
                DevicePicture(image: DeviceArt.still(DeviceLook("desktop-studio-ceramic")!)).frame(width: box.width, height: box.height).position(center).opacity(0.45).accessibilityHidden(true)
            }
        }
        .frame(width: size.width, height: size.height)
        .scaleEffect(zoom, anchor: UnitPoint(x: target.x / size.width, y: target.y / size.height))
        .offset(x: inside ? plan.picture.midX - target.x : 0, y: inside ? plan.picture.midY - target.y : 0)
    }

    private func swipe(_ plan: Plan) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { drag in
                guard !busy, page == .home, !viewer.devices.isEmpty else { return }
                let moved = drag.translation.width / plan.step
                // Nothing further that way: it gives a little and comes back.
                pull = viewer.devices.indices.contains(index - (moved > 0 ? 1 : -1)) ? max(-1, min(1, moved)) : moved * 0.2
            }
            .onEnded { drag in
                let far = drag.predictedEndTranslation.width / plan.step
                withAnimation(Theme.settle) {
                    if abs(far) > 0.4, !busy, page == .home { step(far > 0 ? -1 : 1) }
                    pull = 0
                }
            }
    }

    private func step(_ by: Int) { if viewer.devices.indices.contains(index + by) { chosen = viewer.devices[index + by].id } }

    /// What a press on the button or on the device in front does.
    private func main(_ device: ViewerService.Device) -> MainAction { MainAction(device, account, signIn: signIn) { chosen = device.id; viewer.open(device) } }

    // MARK: Name and button

    @ViewBuilder private var info: some View {
        VStack(spacing: 0) {
            if let problem = viewer.problem {
                Text(problem).font(.system(size: Theme.small)).foregroundStyle(Theme.accent).multilineTextAlignment(.center).frame(maxWidth: 420).fixedSize(horizontal: false, vertical: true).padding(.bottom, 10)
            }
            if let device {
                VStack(spacing: 3) {
                    EditableName(device.name, "Rename \(device.name)", size: 30, isOn: device.isPaired, editing: $renaming) { viewer.rename(device, to: $0) }.id(device.id)
                    Text(!device.isReachable ? (account?.phase == .active ? "Offline" : "Not on this network") : !device.isPaired ? "New" : device.endpoint == nil ? "Ready, over the internet" : "Ready").foregroundStyle(Theme.soft)
                }
                .accessibilityElement(children: .contain)
                .accessibilityAdjustableAction { step($0 == .increment ? 1 : -1) }
                .padding(.bottom, 20)
                let main = main(device)
                Button(main.name) { main.run?() }.buttonStyle(MainButton()).disabled(main.run == nil).keyboardShortcut(.defaultAction)
                if main.isSignIn { Button("Pair without an account") { chosen = device.id; viewer.open(device) }.buttonStyle(LinkButton()).padding(.top, 4) }
                else { RemoveLink(viewer: viewer, device: device) }
                HStack(spacing: 8) {
                    ForEach(viewer.devices) { Circle().fill(Theme.text).opacity($0.id == device.id ? 0.55 : 0.16).frame(width: 7, height: 7) }
                }
                .opacity(viewer.devices.count > 1 ? 1 : 0).padding(.top, 24).accessibilityHidden(true)
            } else {
                Text("No computers yet").font(.system(size: 28, weight: .semibold))
                Text(emptyHelp).foregroundStyle(Theme.soft).multilineTextAlignment(.center).frame(maxWidth: 420).fixedSize(horizontal: false, vertical: true).padding(.top, 6).padding(.bottom, 20)
                if viewer.isBlocked { Button("Open Settings") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }.buttonStyle(MainButton()) }
                else if let account, account.phase != .active { Button("Sign in", action: signIn).buttonStyle(MainButton()) }
            }
        }
        .padding(.horizontal, 28)
        .animation(nil, value: device?.id)
    }

    private var emptyHelp: String {
        if viewer.isBlocked { return "Tiptop may not look for computers on this network. Turn on Local Network for it." }
        return switch account?.phase {
        case nil: "On the computer you want to open, turn on “Let my devices open this Mac” in Settings, then add a device there."
        case .active: "On the computer you want to open, sign in and turn on “Let my devices open this Mac” in Settings."
        default: "Sign in on each of your devices. They find each other by themselves."
        }
    }
}

// MARK: Face ID and PIN

private struct OpeningPanel: View {
    let viewer: ViewerService
    let name: String

    var body: some View {
        VStack(spacing: 6) {
            switch viewer.stage {
            case .pin(let question):
                Text(title(question)).fontWeight(.semibold).padding(.bottom, 10)
                PINField(label: "Your PIN") { viewer.answerPIN(.pin($0)) }
                HStack(spacing: 12) {
                    Button("Use \(Biometric.name)") { viewer.answerPIN(.biometric) }
                    Button("Cancel") { viewer.cancel() }.keyboardShortcut(.cancelAction)
                }
                .padding(.top, 4)
            case .biometric where viewer.codeCheck == nil:
                Image(systemName: Biometric.name == "Touch ID" ? "touchid" : "faceid").font(.system(size: 44, weight: .thin)).foregroundStyle(Theme.soft).accessibilityHidden(true)
                Text("\(Biometric.name) to open \(name)").fontWeight(.semibold).multilineTextAlignment(.center).padding(.top, 8)
                Button("Cancel") { viewer.cancel() }.keyboardShortcut(.cancelAction)
            default:
                ProgressView()
                Button("Cancel") { viewer.cancel() }.keyboardShortcut(.cancelAction).padding(.top, 6)
            }
        }
        .buttonStyle(LinkButton())
        .padding(.horizontal, 24)
        .opacity(viewer.session == nil ? 1 : 0)
    }

    private func title(_ question: PINQuestion) -> String {
        switch question {
        case .first: "Enter your PIN"
        case .wrong(let left): left == 1 ? "Wrong PIN. 1 try left." : "Wrong PIN. \(left) tries left."
        }
    }
}
