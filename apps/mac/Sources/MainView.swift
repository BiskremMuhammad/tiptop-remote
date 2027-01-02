import RemoteKit
import SwiftUI

struct MainView: View {
    enum Page { case home, look, settings, help }
    let updates: Updates?
    @Environment(AppModel.self) private var model
    @State private var page = Page.home
    @State private var signingIn = false
    @State private var asksAccount = false
    /// Over the computers, instead of them.
    private var isOther: Bool { page == .settings || page == .help }
    private var asksPairing: Bool { model.viewer.codeCheck != nil || model.host.request != nil }
    /// Then nothing on the home page or in an open computer can be reached, also not with the keyboard or VoiceOver.
    private var isBehind: Bool { isOther || asksAccount || asksPairing || asksReport }
    private var asksReport: Bool { model.report?.isAsking == true }
    /// Last of all questions, and only when nothing is open or opens.
    private var mayAskReport: Bool { model.report?.isDue == true && isAtHome && !asksAccount && updates?.asked == nil && !model.isBusy }
    private var isAtHome: Bool { page == .home && !asksPairing && model.viewer.pressed == nil && model.viewer.opening == nil && model.viewer.session == nil }

    var body: some View {
        ZStack {
            Backdrop()
            HomeView(viewer: model.viewer, host: model.host, account: model.account, memory: model.firstStart, isCovered: asksAccount || asksReport || model.host.request != nil, hasUpdate: updates?.isOffered == true, page: $page) { signingIn = true }
                .opacity(isOther ? 0 : 1).allowsHitTesting(!isOther).disabled(isBehind)
                // As one container: without it, `accessibilityHidden(false)` brings back everything that is hidden inside, such as the computers behind an open one.
                .accessibilityElement(children: .contain).accessibilityHidden(isBehind)
                // Its buttons turn pale together with the card that covers them.
                .animation(Theme.settle, value: asksPairing).animation(Theme.settle, value: asksAccount)
            if page == .settings {
                SettingsView(model: model, signingIn: signingIn, signIn: { signingIn = true }) { page = .home }.disabled(asksAccount || asksPairing).transition(.opacity.combined(with: .scale(scale: 1.015)))
            }
            if page == .help { HelpPage(done: { page = .home }, licences: Bundle.main.url(forResource: "mac", withExtension: "txt")) { UpdateRows(updates: updates) }.disabled(asksAccount || asksPairing).transition(.opacity.combined(with: .scale(scale: 1.015))) }
            if let report = model.report, report.isAsking { ReportCard(report: report).disabled(asksAccount || asksPairing).accessibilityHidden(asksAccount || asksPairing) }
            PairingCards(viewer: model.viewer, host: model.host).disabled(asksAccount)
            if let account = model.account { AccountCards(account: account, signingIn: $signingIn, isUp: $asksAccount, notices: model.notices, isAtHome: isAtHome && !asksReport) }
        }
        .animation(.easeOut(duration: 0.3), value: page).animation(Theme.settle, value: asksReport)
        .task(id: mayAskReport) {
            guard mayAskReport else { return }
            // The way out of the computer is over by then. And somebody has to see it, because it comes only once.
            repeat { try? await Task.sleep(for: .seconds(1)) } while !NSApp.isActive && !Task.isCancelled
            if !Task.isCancelled { model.report?.ask() }
        }
        // After a card that asks something else.
        .asksIfSure("Get test versions?", Binding { asksAccount || asksPairing || model.isBusy ? nil : updates?.asked } set: { updates?.asked = $0 }) { number in
            Button("Get Test Versions") { updates?.join(number) }
        } note: { _ in Text("You get new versions of Tiptop before everybody else. They can have mistakes.") }
        // Never over an open computer, nor on this Mac while somebody sees it.
        .onChange(of: model.isBusy) { if $1 { updates?.asked = nil } }
        .onChange(of: updates?.wantsHelp, initial: true) {
            guard updates?.wantsHelp == true else { return }
            updates?.wantsHelp = false
            // Not over an open computer. It looks all the same, and the dot says so afterwards.
            if model.viewer.pressed == nil { page = .help }
        }
        .foregroundStyle(Theme.text)
        .font(.system(size: 15))
        // Closing the window is leaving. A device that has this Mac open stays.
        .background { WhenWindowCloses { [weak model] in model?.viewer.closeAll(); model?.report?.closeQuestion() }.accessibilityHidden(true) }
        .onAppear { [weak model] in model?.host.needsWindow = { [weak model] in model?.showWindow?() } }
    }
}

// MARK: Home

private struct HomeView: View {
    let viewer: ViewerService
    let host: HostService
    let account: AccountService?
    let memory: FirstStartMemory
    /// By a question. Then no key does anything here.
    let isCovered: Bool
    let hasUpdate: Bool
    @Binding var page: MainView.Page
    let signIn: () -> Void
    @State private var chosen: String?
    @State private var turn = TurnPlayer()
    @State private var inside = false        // the camera has gone into the screen
    @State private var uncovered = false     // the live picture is showing
    @State private var renaming = false
    @State private var justLeft = false      // the camera is still coming out
    @AppStorage(HomeStyle.key) private var wantsList = false
    @State private var scroll = ListScroll()
    @State private var listStays = false     // for a moment after the change to the carousel
    @State private var wasBuilt = false      // the list, once, to have it ready
    @State private var isThere = false       // the glide to the rows is over
    @State private var arrived = false       // the pictures are in their rows, and the stage is empty
    @State private var extras = RowExtras()  // how much higher rows are because of a message
    @Environment(\.accessibilityReduceMotion) private var still

    /// A page of the first start, instead of the computers.
    private var first: FirstStart? {
        var facts = FirstStart.Facts()
        facts.hasServer = account != nil; facts.isSignedOut = account?.phase == .signedOut || account?.phase == .working; facts.isOnAccount = account?.phase == .active
        facts.hasComputers = viewer.devices.contains(where: \.isPaired); facts.canBeOpened = true; facts.isOn = host.control.isChosen; facts.isAllowed = host.canCapture && host.canControl
        facts.skippedWelcome = memory.skippedWelcome; facts.wasAsked = memory.wasAsked; facts.isAllowing = memory.isAllowing
        return FirstStart.now(facts)
    }
    /// Those on the stage. What is open stays there, whatever else there is to ask.
    private var devices: [ViewerService.Device] { first == nil || viewer.pressed != nil ? viewer.devices : [] }
    /// Signed in, can be opened, and nothing else to open yet.
    private var isReady: Bool { account?.phase == .active && host.isOn && host.canCapture }

    private var index: Int { HomeRow.front(of: devices, pressed: viewer.pressed, chosen: chosen) { $0.isPaired && $0.isReachable } }
    private var device: ViewerService.Device? { devices.isEmpty ? nil : devices[index] }
    private var busy: Bool { viewer.opening != nil || viewer.session != nil || inside }
    private var isList: Bool { HomeStyle.shows(wantsList, devices.count) }
    /// The rows are what one sees. While a computer opens or gets another look, it stands on the stage as always.
    private var showsRows: Bool { isList && !busy && page != .look }
    private var atRest: Bool { showsRows && arrived }

    var body: some View {
        GeometryReader { space in
            let size = space.size, rows = HomeList(.mac, in: size, top: 48, safe: 0, count: devices.count, extra: extras.above(devices.count, devices))
            ZStack {
                ZStack {
                    stage(size, rows).modifier(Arrival(showsRows: showsRows, isThere: $isThere)).animation(nil) { $0.opacity(atRest ? 0 : 1) }
                    if isList || listStays {
                        HomeListView(viewer: viewer, account: account, plan: rows, scroll: scroll, top: 48, shows: showsRows && !justLeft, atRest: atRest, canPress: !busy && !justLeft && !isCovered && page == .home,
                                     extras: $extras, main: main, pair: open, changeLook: { if !busy { choose($0.id); page = .look } }, looksAt: { choose($0.id) }).transition(.ofList)
                    }
                    VStack(spacing: 0) {
                        Spacer()
                        if busy {
                            // Not again on the way out of the computer.
                            if viewer.opening != nil || viewer.session != nil { OpeningPanel(viewer: viewer, name: viewer.openingName).transition(.opacity.combined(with: .offset(y: 10))) }
                        }
                        else if page == .home, first != .permissions { ZStack { if !isList { info.transition(.ofOneView) } }.transition(.opacity.combined(with: .offset(y: -8))) }
                    }
                    .padding(.bottom, 40).frame(width: size.width)
                    .opacity(inside ? 0 : 1)
                }
                // With reduced motion nothing glides: the whole view changes softly.
                .id(still && isList).transition(.opacity)

                if !isList, !busy, page == .home, let problem = viewer.looseProblem {
                    LooseMessage(viewer: viewer, problem: problem, canGo: true, size: Theme.small).padding(.horizontal, 24).padding(.top, 48).frame(maxHeight: .infinity, alignment: .top)
                }
                if first == .permissions, !busy { PermissionsPage(host: host, memory: memory).transition(.opacity) }
                if page == .look, let device {
                    VStack { Spacer(minLength: 250); LookPicker(device: device, pictures: viewer.pictures, isNarrow: false) { viewer.setLook($0, for: device) } done: { page = .home }.id(device.id) }
                        .padding(.bottom, 20).transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if let session = viewer.session {
                    SessionView(session: session, isCovered: isCovered, isThere: uncovered).opacity(uncovered ? 1 : 0)
                    if !uncovered { WayOut(session: session).disabled(isCovered).padding(.bottom, 40).frame(maxHeight: .infinity, alignment: .bottom).transition(.opacity) }
                }
            }
            .animation(still ? nil : Theme.settle, value: page)
            .animation(.easeOut(duration: 0.25), value: first)
            .animation(still ? .easeInOut(duration: 0.2) : Theme.glide, value: isList)
            .animation(still ? nil : Theme.settle, value: viewer.opening)
            .animation(still ? nil : Theme.settle, value: index)
        }
        .ignoresSafeArea()
        .overlay(alignment: .topTrailing) {
            if !busy {
                HStack(spacing: 4) {
                    if device != nil, !isList { Button("Change look") { page = page == .look ? .home : .look }.transition(.ofOneView) }
                    if devices.count > 1, page == .home { HomeStyleButton(isList: $wantsList) }
                    ThemeSwitch()
                    if first == .welcome { Button("Not now") { memory.skipWelcome(account) }.keyboardShortcut(.cancelAction) }
                    else if first == nil {
                        HelpButton(hasDot: hasUpdate) { page = .help }
                        Button("Settings") { page = .settings }
                    }
                }
                .buttonStyle(QuietButton()).padding(.trailing, 12).padding(.top, 8).ignoresSafeArea()
            }
        }
        // Whoever has it on already was never asked here, and turning it off is an answer too.
        .onChange(of: host.control.isChosen, initial: true) { if $1 { memory.wasAsked = true } }
        .onChange(of: viewer.opening) { _, now in
            guard let device else { return }
            if now == device.id { page = .home; turn.face(device, still: still) }
            else if now == nil, viewer.session == nil { turn.goBack(still: still) }
        }
        .task(id: devices.map(\.look)) {
            guard devices.count > 1 else { return }
            await RowArt.shared.prepare(devices.map(\.look))
            // Built once where nobody sees it. The first time takes the system much longer, and the first change would stand still for it.
            guard !wasBuilt, !Task.isCancelled else { return }
            wasBuilt = true
            if !isList { listStays = true; try? await Task.sleep(for: .milliseconds(300)); listStays = isList }
        }
        .task(id: isList) {
            if !isList { try? await Task.sleep(for: .milliseconds(300)) }
            if !Task.isCancelled { listStays = isList }
        }
        .task(id: showsRows && isThere) {
            // The stage brings the pictures to their rows. A moment after they stopped, the rows have their own.
            guard showsRows, isThere else { arrived = false; return }
            guard (try? await Task.sleep(for: .milliseconds(150))) != nil else { return }
            arrived = true
            DeviceArt.forgetStills()
        }
        .onChange(of: device?.id) { renaming = false }
        .onChange(of: page) { renaming = false }
        .saysProblems(of: viewer)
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
        // Someone still clicking in the computer doesn't mean to open it again.
        justLeft = true
        Task { try? await Task.sleep(for: .milliseconds(500)); justLeft = false }
        uncovered = false
        withAnimation(still ? nil : Theme.dive) { inside = false }
        turn.goBack(still: still)
    }

    // MARK: Devices on stage

    private func stage(_ size: CGSize, _ rows: HomeList) -> some View {
        // Read here and not in the ForEach, which asks again on its own: with reduced motion the pictures of the view that fades away would jump to the new places.
        let isList = isList, showsRows = showsRows, atRest = atRest
        let room = CGSize(width: size.width, height: size.height - 176)
        let width = min(size.width * 0.62, room.height * 1.28), box = CGSize(width: width, height: width * 0.8)
        let center = CGPoint(x: size.width / 2, y: room.height / 2 + box.height * 0.04)
        // Above the page with the looks. The device has air around it in its picture, so that may be a little larger than the room.
        let above = max(150, size.height - 20 - LookPicker.height(device, viewer.pictures, isNarrow: false, room: size.height - 270) - 44)
        let choosing = min(0.72, above * 1.15 / box.height), aside = min(-box.height * 0.12, 44 + above / 2 - center.y)
        let look = device?.look ?? .fallback, screen = DeviceArt.screen(look), shift = DeviceArt.shift(look, step: turn.step(of: device?.id)) * box.height
        let target = CGPoint(x: center.x + (screen.midX - 0.5) * box.width, y: center.y + shift + (screen.midY - 0.5) * box.height)
        let zoom = inside ? max(size.width / (screen.width * box.width), size.height / (screen.height * box.height)) : 1

        return ZStack {
            ForEach(Array(devices.enumerated()), id: \.element.id) { i, item in
                let place = i - index, front = place == 0, isNeighbour = abs(place) == 1 && !busy && page == .home && !isList
                // In a list everybody has a row, and only the one in front leaves it.
                let isRow = isList && (showsRows || !front), shown = stagePicture(item, turn: turn, away: place, inList: isList, atRest: atRest)
                let inRow = isRow ? rows.picture(item.look).width / box.width : 1
                Button { choose(item.id) } label: {
                    DevicePicture(image: shown.image, look: item.look, step: front ? turn.step(of: item.id) : 0, screen: viewer.pictures.on(item.id, item.system), size: shown.size, shadow: isRow ? rows.shadow(item.look, step: front ? turn.step(of: item.id) : 0, scale: inRow) : nil)
                        .frame(width: box.width, height: box.height).contentShape(.rect)
                }
                    .buttonStyle(StillButton()).allowsHitTesting(isNeighbour).disabled(!isNeighbour)
                    .accessibilityLabel(item.name).accessibilityValue(item.state(account)).accessibilityHidden(!isNeighbour)
                    .pressable(front ? shown.image : nil, look: item.look, action: front && !isList && !busy && !justLeft && !renaming && page == .home ? main(item).run : nil)
                    .scaleEffect(isRow ? inRow : front ? (page == .look ? choosing : 1) : 0.36)
                    .opacity(isRow ? (showsRows ? item.rowOpacity : 0) : front ? 1 : abs(place) == 1 && !busy && page == .home ? 0.62 : 0)
                    .position(isRow ? rows.center(item.look, at: rows.middle(i, above: extras.above(i, devices)))
                        : CGPoint(x: center.x + (front ? 0 : CGFloat(place) * box.width * 0.6), y: center.y + (front ? (page == .look ? aside : shift) : box.height * 0.1)))
                    .modifier(FollowsScroll(scroll: scroll, isOn: isRow))
                    .zIndex(front ? 1 : 0)
            }
            if devices.isEmpty, first != .permissions {
                // On the pages about this Mac it is this Mac.
                let isThis = first != nil || isReady, look = isThis ? DeviceLook.thisMac : DeviceLook("desktop-studio-ceramic")!
                DevicePicture(image: DeviceArt.still(look), look: look, screen: viewer.pictures.on("", nil)).frame(width: box.width, height: box.height).position(center).opacity(isThis ? 1 : 0.45).accessibilityHidden(true)
            }
        }
        .preparing(devices, around: index, reach: isList ? (atRest ? nil : 0) : 3)
        .frame(width: size.width, height: size.height)
        .scaleEffect(zoom, anchor: UnitPoint(x: target.x / size.width, y: target.y / size.height))
        .offset(x: inside ? size.width / 2 - target.x : 0, y: inside ? size.height / 2 - target.y : 0)
        .background {
            // The arrow keys move along the row.
            if !renaming, !isList, !isCovered {
                Button("Previous computer") { step(-1) }.keyboardShortcut(.leftArrow, modifiers: []).hidden()
                Button("Next computer") { step(1) }.keyboardShortcut(.rightArrow, modifiers: []).hidden()
            }
        }
    }

    private func step(_ by: Int) {
        if !busy, !renaming, page == .home, devices.indices.contains(index + by) { choose(devices[index + by].id) }
    }

    /// What a press on the button or on the device in front does.
    private func main(_ device: ViewerService.Device) -> MainAction { MainAction(device, account, viewer.problem(of: device), signIn: signIn) { open(device) } }
    /// Only what begins to open comes to the front, and nothing takes its place until that is over.
    private func open(_ device: ViewerService.Device) { if viewer.open(device) { chosen = device.id } }
    private func choose(_ id: String) { if viewer.opening == nil, viewer.session == nil { chosen = id } }

    // MARK: Name and button

    @ViewBuilder private var info: some View {
        VStack(spacing: 0) {
            if let device {
                EditableName(device.name, "Rename \(device.name)", size: 28, isOn: device.isPaired, editing: $renaming) { viewer.rename(device, to: $0) }.id(device.id)
                StageState(device: device, account: account, problem: viewer.problem(of: device)).padding(.top, 3).padding(.bottom, 18)
                if renaming {
                    // Return belongs to the name now, not to the button.
                    Text("Return to save, Esc to cancel").font(.system(size: Theme.small)).foregroundStyle(Theme.soft).frame(height: 44)
                } else {
                    let main = main(device)
                    Button(main.name) { main.run?() }.buttonStyle(MainButton()).disabled(main.run == nil).onReturn(!justLeft && !isCovered && page == .home) { if let device = self.device { self.main(device).run?() } }
                    if main.isSignIn { Button("Pair without an account") { open(device) }.buttonStyle(LinkButton()).padding(.top, 4) }
                    else { RemoveLink(viewer: viewer, device: device) }
                }
            } else if first != nil || isReady {
                VStack(spacing: 0) {
                    if first == .welcome, let account { WelcomeWords(account: account) }
                    else if first == .question { OpenThisMacWords(host: host, memory: memory) }
                    else {
                        PageTitle("This Mac is ready")
                        PageNote("Now sign in on your phone or another computer.")
                    }
                }
                // The title is at the same place on all of them.
                .frame(minHeight: 152, alignment: .top)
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
        let isStuck = host.control.isStuck
        return switch account?.phase {
        case nil where isStuck, .active where isStuck: "Your devices may not reach this Mac right now. Settings says why."
        case nil where host.isOn && !host.canCapture, .active where host.isOn && !host.canCapture: "Your devices can’t see this Mac yet. Allow screen recording in Settings."
        case nil: host.isOn ? "This Mac is ready to be opened. Go to your other Mac and click Pair there."
            : "Want to open this Mac from another one? Turn it on in Settings.\nWant to open another Mac? Do the same on that Mac."
        case .active: host.isOn ? "This Mac is ready. Sign in on your other devices to open it from there."
            : "On the computer you want to open, sign in and turn on\n“Let my devices open this Mac” in Settings."
        default: "Sign in on each of your devices. They find each other by themselves."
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
                Text(NameWords.pin(name)).fontWeight(.semibold).multilineTextAlignment(.center).lineLimit(2).frame(maxWidth: 420).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                if question != .first { WrongPIN(question: question) }
                PINField(label: NameWords.pin(name)) { viewer.answerPIN(.pin($0)) }.padding(.vertical, 6)
                HStack(spacing: 0) {
                    Button("Use Touch ID") { viewer.answerPIN(.biometric) }
                    Button("Cancel") { viewer.cancel() }.keyboardShortcut(.cancelAction)
                }
            case .biometric:
                OpeningStep(words: NameWords.biometric(name)) {
                    Image(systemName: "touchid").font(.system(size: 44, weight: .thin)).foregroundStyle(Theme.soft).accessibilityHidden(true)
                } ways: {
                    // A new computer has no PIN yet.
                    if viewer.hasPIN, !viewer.isPairing { Button("Use PIN") { viewer.usePIN() } }
                    Button("Cancel") { viewer.cancel() }.keyboardShortcut(.cancelAction)
                }
            // The card with the code has its own way out.
            default: if viewer.codeCheck == nil { OpeningWait(stage: viewer.stage) { viewer.cancel() } }
            }
        }
        .buttonStyle(LinkButton())
        .opacity(viewer.session == nil ? 1 : 0).disabled(viewer.session != nil)
    }
}

// MARK: Pairing

private struct PairingCards: View {
    let viewer: ViewerService
    let host: HostService

    var body: some View {
        ZStack {
            if let check = viewer.codeCheck {
                PairingCard(title: NameWords.code(check.host), code: check.code, names: NameWords.picked(check.picked, check.host), no: "No", yes: "Yes, pair") { viewer.answerCode($0) }
            } else if let request = host.request {
                PairingCard(title: "Let \(request.deviceName) open this Mac?", code: request.code, note: "Only if it shows the same code.", no: "Don’t allow", yes: "Allow") { $0 ? host.allow() : host.reply(false) }
            }
        }
        .animation(Theme.settle, value: viewer.codeCheck?.code).animation(Theme.settle, value: host.request?.code)
    }
}

// MARK: Inside a device

struct SessionView: View {
    let session: RemoteSession, isCovered: Bool
    /// The picture is there, and the way into it is over.
    let isThere: Bool
    @State private var isFull = false
    @State private var edge = TopBar()
    private var showsBar: Bool { edge.isShown }
    @AppStorage(SmallControls.setting) private var isSmall = false
    /// Of the one button instead of the bar, and where the words below it end.
    @State private var round = CGRect.zero
    @State private var below: CGFloat = 0
    /// The controls were opened from the bar, which had come down.
    @State private var isFromBar = false
    /// Its own buttons come and go with the bar.
    @State private var window: NSWindow?
    @State private var isKey = false
    /// Then the top belongs to our bar. A question, another window or another app gives it back to the Mac.
    private var ownsTop: Bool { isFull && isKey && isThere && !isCovered }
    /// The bar lies over the picture, when it is there at all.
    private var isOver: Bool { isFull || isSmall }
    private var hasBar: Bool { !isOver || showsBar || controls.isOpen }
    private var hidesButtons: Bool { isSmall && !isFull && !hasBar && isThere && !isCovered }
    @State private var icon = CGRect.zero
    /// The system's window for choosing files, while it is up.
    @State private var chooser: NSOpenPanel?
    private var controls: SessionControls { session.controls }
    private static let larger = "arrow.up.left.and.arrow.down.right", smaller = "arrow.down.right.and.arrow.up.left"

    var body: some View {
        let tips = isCovered ? nil : controls.tips
        ZStack(alignment: .top) {
            Color.black
            RemoteScreen(session: session, isCovered: isCovered).environment(\.isEnabled, true)
                .overlay { if let tips { Tips(kind: tips, columns: 1, top: isSmall && !hasBar ? max(below, round.maxY) : 0) { controls.closeTips() }.transition(.opacity) } }
                .overlay { ShortcutLayer(session: session, top: isOver && hasBar ? 40 : 0) }.padding(.top, isOver ? 0 : 40)
            SlowDisplay(displays: session.displays).frame(maxWidth: .infinity, maxHeight: .infinity)
            if session.files.isDropping { dropHint.transition(.opacity) }
            if !isSmall || hasBar { DisplayNote(displays: session.displays).padding(.top, hasBar ? 52 : session.files.isQuiet ? 12 : 54) }
            // In full screen there is no bar to say it in.
            if isSmall {
                if !hasBar {
                    SmallMessages(session: session, icon: round)
                    SmallButton(session: session, isOnSide: false, frame: $round, below: $below).transition(.opacity)
                }
            } else if isFull, !hasBar, !session.files.isQuiet {
                FileStatus(files: session.files).padding(.horizontal, 14).frame(height: 34).background(Theme.panel, in: .capsule).shadow(color: Theme.shadow, radius: 18, y: 8)
                    .padding(.top, 12).transition(.opacity.combined(with: .offset(y: -8)))
            }
            if hasBar { bar.transition(.move(edge: .top)) }
            if !isCovered {
                ControlsLayer(session: session, icon: isSmall && !isFromBar ? round : icon, bar: 40, setZoom: { session.screen.setZoom($0) }, tiles: Tile.files(session, send: chooseFiles) + [
                    Tile(name: isFull ? "Exit full screen" : "Full screen", icon: isFull ? Self.smaller : Self.larger, letter: "F") { controls.close(); session.screen.window?.toggleFullScreen(nil) },
                    Tile(name: "Tips", icon: "lightbulb") { controls.show(.zoom) }])
            }
        }
        .animation(.easeOut(duration: 0.2), value: controls.isOpen).animation(Theme.quick, value: tips)
        .task(id: isThere && !isCovered) { if isThere, !isCovered { controls.showOnce(.zoom) } }
        .onChange(of: isOver && hasBar) { controls.hasBarAbove = $1 }
        .onChange(of: [showsBar, controls.isOpen]) { if !controls.isOpen { isFromBar = showsBar } }
        .onChange(of: hidesButtons) { showButtons(!hidesButtons) }
        .onChange(of: window) { showButtons(!hidesButtons) }
        .onChange(of: ownsTop, initial: true) { MenuBar.keepAway(ownsTop, in: window) }
        // First the picture, then the bar.
        .onChange(of: controls.isAtTop) { if $1 { change { $0.pictureIsAtTop() } } }
        // Out of the window, or to its own buttons, nothing is heard of the mouse.
        .task(id: isOver && showsBar && !controls.isOpen) {
            while isOver, showsBar, !controls.isOpen, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(TopBar.every))
                if !Task.isCancelled, let window { change { $0.look(mouse: NSEvent.mouseLocation, window: isFull ? window.screen?.frame ?? window.frame : window.frame, isOpen: controls.isOpen) } }
            }
        }
        .onChange(of: isCovered) { if isCovered { controls.close(); controls.closeList() } }
        // The computer is gone, so there is nobody to send them to.
        .onDisappear { chooser?.cancel(nil); showButtons(true); MenuBar.keepAway(false, in: window) }
        .animation(.easeOut(duration: 0.2), value: session.files.isDropping).animation(.easeOut(duration: 0.25), value: session.files.isQuiet)
        .onContinuousHover { phase in
            var y: CGFloat?
            if case .active(let point) = phase { y = point.y }
            // Beside the camera of a MacBook the mouse goes higher than the window.
            else if isFull, let window, NSEvent.mouseLocation.y >= window.frame.maxY { y = 0 }
            guard isOver, let y else { return change { $0.left() } }
            change { $0.moved(to: y, isFull: isFull, isAtTop: controls.isAtTop, isOpen: controls.isOpen) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { if $0.object as? NSWindow === session.screen.window { isFull = true; edge = TopBar() } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { if $0.object as? NSWindow === session.screen.window { isFull = false; MenuBar.keepAway(false, in: window) } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { if $0.object as? NSWindow === session.screen.window { isKey = true } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { if $0.object as? NSWindow === session.screen.window { isKey = false } }
        .onAppear {
            session.screen.files = session.files
            controls.shortcuts = shortcuts
            // Only these, or the screen would keep its own session.
            session.screen.entered = { [window = $window, isFull = $isFull, isKey = $isKey] in window.wrappedValue = $0; isFull.wrappedValue = $0.styleMask.contains(.fullScreen); isKey.wrappedValue = $0.isKeyWindow }
        }
        .ignoresSafeArea()
    }

    private func showButtons(_ on: Bool) {
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { window?.standardWindowButton(button)?.isHidden = !on }
    }
    private func change(_ how: (inout TopBar) -> Void) {
        var next = edge
        how(&next)
        if next != edge { withAnimation(.easeOut(duration: 0.2)) { edge = next } }
    }

    /// Only what is the same for the whole session: this view may be another one by then.
    private var shortcuts: () -> [Shortcut] {
        { [session, controls, chooser = $chooser, isFull = $isFull] in
            session.displayShortcuts + Tile.shortcuts(session) { Self.chooseFiles(session, chooser) } + [
                Shortcut(letter: "F", name: isFull.wrappedValue ? "Exit full screen" : "Full screen", icon: isFull.wrappedValue ? Self.smaller : Self.larger) { controls.close(); session.screen.window?.toggleFullScreen(nil) },
                Shortcut(letter: "C", name: "Controls", icon: "slider.horizontal.3", leadsAway: true) { controls.isOpen ? controls.close() : controls.openByKeyboard() },
                Shortcut(letter: "L", name: "Leave", icon: "xmark", leadsAway: true) { session.leave() }]
        }
    }

    private func chooseFiles() { Self.chooseFiles(session, $chooser) }
    private static func chooseFiles(_ session: RemoteSession, _ chooser: Binding<NSOpenPanel?>) {
        guard let window = session.screen.window else { return }
        let panel = NSOpenPanel(), files = session.files
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        chooser.wrappedValue = panel
        panel.beginSheetModal(for: window) { chooser.wrappedValue = nil; if $0 == .OK { files.send(panel.urls) } }
    }

    private var dropHint: some View {
        VStack(spacing: 6) {
            Image(systemName: "arrow.down.circle").font(.system(size: 34, weight: .thin)).foregroundStyle(Theme.accent)
            Text("Drop to send").font(.system(size: 17, weight: .semibold))
            Text("Goes to Downloads on \(session.name)").font(.system(size: 13)).foregroundStyle(Theme.soft)
        }
        .padding(.horizontal, 36).padding(.vertical, 26).background(Theme.panel, in: .rect(cornerRadius: 22)).shadow(color: Theme.shadow, radius: 40, y: 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity).allowsHitTesting(false)
    }

    private var bar: some View {
        BarRow(side: 0, moves: !session.displays.choice.isEmpty, taken: session.files.isQuiet ? 84 : nil) {
            // Next to the window's own buttons.
            FileStatus(files: session.files).frame(maxWidth: 300, alignment: .leading).padding(.leading, 84)
            Text(session.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
            HStack(spacing: 4) {
                SlowConnection(session: session).padding(.trailing, 8)
                if isFull { Button("Exit full screen") { session.screen.window?.toggleFullScreen(nil) }.says("Exit full screen", "F") }
                NextDisplayButton(session: session) { NextDisplaySign() }
                ControlsButton(session: session, frame: $icon) { ControlsSign(session: session) }
                Button("Leave") { session.leave() }.says("Leave", "L")
            }
            .buttonStyle(QuietButton()).padding(.trailing, 10)
        }
        .frame(height: 40).background { Theme.base.gesture(TapGesture().onEnded { controls.closeAll() }, including: controls.isOpen || controls.isListing ? .all : .none) }
    }
}

/// In full screen the Mac's menu bar slides down over our bar, together with the window's title. So both stay away while a computer has the whole screen.
/// Changing apps, Mission Control and quitting by force work as always.
@MainActor private enum MenuBar {
    private static var isAway = false
    private static var ends: [Any] = []
    private weak static var full: NSWindow?
    static func keepAway(_ away: Bool, in window: NSWindow?) {
        guard away != isAway, let window, window.styleMask.contains(.fullScreen) else { return }
        (isAway, full) = (away, window)
        // The menu bar can only be hidden with the Dock. Other combinations are an exception.
        NSApp.presentationOptions = away ? [.fullScreen, .hideMenuBar, .hideDock] : [.fullScreen, .autoHideMenuBar, .autoHideDock]
        // Also long after the computer was left.
        guard ends.isEmpty else { return }
        ends = [NSWindow.didExitFullScreenNotification, NSWindow.willCloseNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: .main) { note in
                let window = note.object as AnyObject?
                MainActor.assumeIsolated { if let full, window === full { isAway = false; NSApp.presentationOptions = [] } }
            }
        }
    }
}
