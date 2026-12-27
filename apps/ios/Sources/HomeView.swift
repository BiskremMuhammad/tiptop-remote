import AVFoundation
import RemoteKit
import SwiftUI

/// One computer centre stage, its name and one button. Swipe for the next one.
struct HomeView: View {
    let viewer: ViewerService
    let account: AccountService?
    let memory: FirstStartMemory
    /// By a question. Then Return on a keyboard opens nothing here.
    let isCovered: Bool
    @Binding var page: MainView.Page
    let signIn: () -> Void
    @State private var chosen: String?
    @State private var pull: CGFloat = 0     // how far the finger has moved the row, in computers
    @State private var turn = TurnPlayer()
    @State private var inside = false        // the camera has gone into the screen
    @State private var uncovered = false     // the live picture is showing
    @State private var renaming = false
    @State private var justLeft = false      // the camera is still coming out
    @State private var keyboard: CGFloat = 0     // what it covers in the end. Only for reduced motion.
    @State private var infoHeight: CGFloat = 0   // the name, the button and what is below it
    @AppStorage(HomeStyle.key) private var wantsList = false
    @State private var scroll = ListScroll()
    @State private var listStays = false     // for a moment after the change to the carousel
    @State private var wasBuilt = false      // the list, once, to have it ready
    @State private var isThere = false       // the glide to the rows is over
    @State private var arrived = false       // the pictures are in their rows, and the stage is empty
    /// What the status bar takes. It is away while a computer is open, but the list has to stay where it was, or it would come back scrolled less far.
    @State private var listTop: CGFloat = 0
    @State private var extras = RowExtras()  // how much higher rows are because of a message or large text
    @State private var question: CGFloat = 0 // how high the words and buttons are while one opens, with large text
    @Environment(\.accessibilityReduceMotion) private var still

    /// The page of the first start, instead of the computers.
    private var first: FirstStart? {
        var facts = FirstStart.Facts()
        facts.hasServer = account != nil; facts.isSignedOut = account?.phase == .signedOut || account?.phase == .working; facts.isOnAccount = account?.phase == .active
        facts.hasComputers = viewer.devices.contains(where: \.isPaired); facts.skippedWelcome = memory.skippedWelcome
        return FirstStart.now(facts)
    }
    /// Those on the stage. What is open stays there, whatever else there is to ask.
    private var devices: [ViewerService.Device] { first == nil || viewer.pressed != nil ? viewer.devices : [] }

    private var index: Int { HomeRow.front(of: devices, pressed: viewer.pressed, chosen: chosen) { $0.isPaired && $0.isReachable } }
    private var device: ViewerService.Device? { devices.isEmpty ? nil : devices[index] }
    private var busy: Bool { viewer.opening != nil || viewer.session != nil || inside }
    private var isList: Bool { HomeStyle.shows(wantsList, devices.count) }
    /// The rows are what one sees. While a computer opens or gets another look, it stands on the stage as always.
    private var showsRows: Bool { isList && !busy && page != .look }
    private var atRest: Bool { showsRows && arrived }
    private var asksPIN: Bool { if viewer.opening != nil, case .pin = viewer.stage { true } else { false } }

    var body: some View {
        GeometryReader { space in
            let (size, safe) = room(space)
            let hasHomeBar = (home ?? safe.bottom) > 0
            let plan = Plan(size, safe, home: home, info: infoHeight, question: question, title: asksPIN ? PINTitle.more(viewer.openingName, in: size.width) : 0, look: { LookPicker.height(device, viewer.pictures, isNarrow: $0, hasHomeBar: hasHomeBar, room: $1) }, shows: asksPIN ? .pin : busy ? .opening : page == .look ? .look : .name)
            let top = max(safe.top, listTop) + 52, rows = HomeList(.phone, in: plan.size, top: top, safe: min(safe.bottom, home ?? safe.bottom), count: devices.count, extra: extras.above(devices.count, devices),
                                                                    text: (Theme.body, Theme.small), hasPictures: Theme.body < 40 || plan.size.width >= 600)
            ZStack {
                ZStack {
                    stage(plan, rows).modifier(Arrival(showsRows: showsRows, isThere: $isThere)).animation(nil) { $0.opacity(atRest || !plan.hasPicture && !inside && !showsRows ? 0 : 1) }
                        // On its side its foot would look out from under the card with the code.
                        .animation(still ? nil : Theme.settle) { $0.opacity(plan.onSide && viewer.codeCheck != nil ? 0 : 1) }
                    if isList || listStays {
                        HomeListView(viewer: viewer, account: account, plan: rows, scroll: scroll, top: top, keyboard: max(0, safe.bottom - (home ?? safe.bottom)), shows: showsRows && !justLeft, atRest: atRest, canPress: !busy && !justLeft && !isCovered && page == .home,
                                     extras: $extras, main: main, pair: open, changeLook: { if !busy { choose($0.id); page = .look } }, looksAt: { choose($0.id) }).transition(.ofList)
                    }
                    Group {
                        if busy {
                            // Not again on the way out of the computer.
                            if viewer.opening != nil || viewer.session != nil { OpeningPanel(viewer: viewer, name: viewer.openingName, isWide: plan.onSide, high: $question).transition(.opacity.combined(with: .offset(y: 10))) }
                        }
                        else if page == .home { ZStack { if !isList { info(plan).transition(.ofOneView) } }.transition(.opacity.combined(with: .offset(y: -8))) }
                        else if page == .look, let device { LookPicker(device: device, pictures: viewer.pictures, isNarrow: plan.isNarrow, hasHomeBar: hasHomeBar) { viewer.setLook($0, for: device) } done: { page = .home }.id(device.id).transition(.move(edge: .bottom).combined(with: .opacity)) }
                    }
                    .frame(width: plan.panel.width, height: plan.panel.height, alignment: plan.isUpright && page != .look && plan.hasPicture ? .top : .center).position(x: plan.panel.midX, y: plan.panel.midY)
                    .opacity(inside ? 0 : 1)

                    if plan.isUpright, !busy, page == .home { ZStack { if !isList { dots.transition(.ofOneView) } }.position(x: plan.size.width / 2, y: plan.dots) }
                }
                // With reduced motion nothing glides: the whole view changes softly.
                .id(still && isList).transition(.opacity)

                if !isList, !busy, page == .home, let problem = viewer.looseProblem {
                    LooseMessage(viewer: viewer, problem: problem, canGo: true, size: Theme.small).padding(.horizontal, 16).padding(.top, top).frame(maxHeight: .infinity, alignment: .top)
                }

                if !busy {
                    // Without room for all of them, light or dark goes first. Settings has it too.
                    ViewThatFits(in: .horizontal) { topRow(hasTheme: true); topRow(hasTheme: false) }
                    .buttonStyle(QuietButton(inBar: true)).padding(.trailing, space.safeAreaInsets.trailing + 6).padding(.top, space.safeAreaInsets.top)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
            }
            .frame(width: plan.size.width, height: plan.size.height)
            .contentShape(.rect)
            .gesture(swipe(plan), including: isList ? .subviews : .all)
            .ignoresSafeArea()
            .onChange(of: safe.top, initial: true) { listTop = max(listTop, $1) }.onChange(of: size.width) { listTop = safe.top }
            .animation(still ? nil : Theme.settle, value: page)
            .animation(still ? .easeInOut(duration: 0.2) : Theme.glide, value: isList)
            .animation(still ? nil : Theme.settle, value: viewer.opening)
            .animation(still ? nil : Theme.settle, value: asksPIN)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard still, let window, let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            keyboard = max(0, window.bounds.maxY - window.convert(frame, from: window.screen.coordinateSpace).minY)
        }
        .overlay {
            if let session = viewer.session {
                SessionView(session: session, isCovered: isCovered).opacity(uncovered ? 1 : 0)
                if !uncovered { WayOut(session: session).disabled(isCovered).padding(.bottom, 24).frame(maxHeight: .infinity, alignment: .bottom).transition(.opacity) }
            }
        }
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
        .onChange(of: viewer.problem) { if let problem = viewer.spokenProblem { AccessibilityNotification.Announcement(problem).post() } }
        .onChange(of: viewer.session == nil) { _, gone in gone ? comeOut() : goIn() }
        .task(id: viewer.session?.hasPicture) { if viewer.session?.hasPicture == true { await uncover() } }
    }

    private func topRow(hasTheme: Bool) -> some View {
        HStack(spacing: 0) {
            if device != nil, !isList { Button("Change look") { page = page == .look ? .home : .look }.transition(.ofOneView) }
            if devices.count > 1, page == .home { HomeStyleButton(isList: $wantsList) }
            if hasTheme { ThemeSwitch() }
            if first == .welcome { Button("Not now") { memory.skipWelcome(account) } }
            else {
                HelpButton { page = .help }
                Button("Settings") { page = .settings }
            }
        }
        .lineLimit(1)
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

    // MARK: Computers on stage

    private var window: UIWindow? { UIApplication.shared.connectedScenes.lazy.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first }
    /// The home indicator alone, also while the keyboard is open. Nil before there is a key window, and then there is no keyboard either.
    private var home: CGFloat? { window?.safeAreaInsets.bottom }

    /// iOS makes room for the keyboard bit by bit, and everything would slide along. With reduced motion there is only before and after.
    private func room(_ space: GeometryProxy) -> (CGSize, EdgeInsets) {
        var size = space.size, safe = space.safeAreaInsets
        if still, let home {
            size.height += safe.bottom - max(home, keyboard)
            safe.bottom = max(home, keyboard)
        }
        return (size, safe)
    }

    /// Where things go: the computer above its name, or beside it on a phone that lies on its side.
    @MainActor private struct Plan {
        enum Shows { case name, look, opening, pin }
        let size: CGSize, panel: CGRect
        /// From one computer to the next.
        let step: CGFloat
        /// Where the live picture will be, so that going into the screen ends exactly there.
        let picture: CGRect
        let onSide: Bool
        /// An upright phone: the computer, its name and the button are one group in the middle, and the dots stay at the bottom.
        let isUpright: Bool
        /// Whether the page with the looks has as much room as on a phone.
        let isNarrow: Bool
        let dots: CGFloat
        /// Between the name and the state, and from there to the button.
        let underName: CGFloat, underState: CGFloat
        /// False when large words need the room of the computer.
        let hasPicture: Bool
        private static let leastPicture: CGFloat = 90
        /// For all other screens: one place for every computer.
        private let box: CGSize, center: CGPoint
        /// On an upright phone every computer stands on this line, as large as this allows. Its picture has air around it, which doesn't count.
        private let ground: CGFloat, largest: CGSize

        init(_ space: CGSize, _ safe: EdgeInsets, home: CGFloat?, info: CGFloat, question: CGFloat, title: CGFloat, look: (_ isNarrow: Bool, _ room: CGFloat) -> CGFloat, shows: Shows) {
            size = CGSize(width: space.width + safe.leading + safe.trailing, height: space.height + safe.top + safe.bottom)
            onSide = size.height < 500 && size.width > size.height
            isUpright = !onSide && size.width < 500
            isNarrow = isUpright || onSide
            let top = safe.top + (onSide ? 10 : 44), bottom = size.height - safe.bottom
            let screen = CGRect(x: safe.leading, y: onSide ? 0 : safe.top + 48, width: size.width - safe.leading - safe.trailing, height: size.height - (onSide ? 0 : safe.top + 48))
            picture = AVMakeRect(aspectRatio: CGSize(width: 16, height: 10), insideRect: screen)
            let home = min(safe.bottom, home ?? safe.bottom)
            // Where they always were, to the pixel. They used to stand in the middle of a panel, which gave this number.
            dots = size.height - home - 31.1

            // It leaves 152 for the computer above, and then its shapes scroll. Only on the smallest phones a little less, for one whole row and the top of the next.
            let looks = isUpright ? look(true, max(323, bottom - 8 - 30 - 152 - top)) : look(isNarrow, .infinity)

            // Only large words are measured. The others have the designer's room.
            let isLarge = Theme.isLarge, asked = isLarge && question > 0 && (shows == .pin || shows == .opening) ? question : nil
            if isUpright {
                let isSmall = size.height < 700, typing = safe.bottom > home   // the keyboard, for a new name
                underName = isSmall ? 7 : 8; underState = isSmall ? 28 : 31
                // From the computer to the line of its name, and from there to the end of the button. Where room is needed below, everything is closer.
                let wide: CGFloat = isSmall ? 42 : 49, words: CGFloat = isSmall ? 140 : 144
                let gap: CGFloat = switch shows {
                case .pin, .look: 30
                case .name, .opening: typing ? 30 : wide
                }
                // In the middle for a computer of usual height, a little higher because of the round air below it.
                let free = dots - top - size.width * 0.6 - wide - words
                let middle = top + max(0, free) * 0.48 + size.width * 0.6
                // Only what wouldn't fit below moves the computer up, and only as far as it needs.
                let needs: CGFloat = switch shows {
                case .pin: gap + (asked ?? 376 + title)
                case .look: gap + looks + 8
                case .name, .opening: typing ? gap + 73 * max(1, Theme.text(30) / 30) + underName : asked.map { gap + $0 } ?? 0
                }
                // The same for a link or a long message below the button, which would run into the dots.
                let wanted = min(middle, bottom - needs, shows == .name && !typing ? dots - 16 - info - gap : .infinity)
                hasPicture = !isLarge || wanted - top - 6 >= Self.leastPicture
                // Without the computer the words begin where it would.
                ground = hasPicture ? wanted : (shows == .pin || shows == .opening ? safe.top : top) + 8 - gap
                // On a small phone it then also gets smaller, or it would reach the top row, or the status bar when that row is gone.
                // Turned to the front, a laptop is up to 25% taller.
                let room = shows == .pin ? (ground - safe.top - 12) / 1.25 : ground - top - 6
                // In a very low window there may be no room at all.
                largest = CGSize(width: size.width * 0.76, height: max(1, min(size.width * 0.66, room)))
                panel = shows == .look ? CGRect(x: 0, y: bottom - 8 - looks, width: size.width, height: looks) : CGRect(x: 0, y: ground + gap, width: size.width, height: max(0, (isLarge && shows == .name && !typing ? dots - 16 : bottom) - ground - gap))
                step = size.width * 0.56
                box = .zero; center = .zero
            } else {
                let below: CGFloat = switch shows { case .pin: asked.map { $0 + 24 } ?? 390 + title; case .look: min(looks + 20, max(280, size.height * 0.62)); case .name: isLarge ? max(214, info + 24) : 214; case .opening: max(214, (asked ?? 0) + 24) }
                // Beside a phone's keys the words need the whole width, and above them on an iPad sometimes the whole height.
                hasPicture = !isLarge || (onSide ? shows != .pin : bottom - below - top >= Self.leastPicture * 2)
                panel = !hasPicture ? CGRect(x: safe.leading, y: shows == .name ? top : safe.top, width: size.width - safe.leading - safe.trailing, height: max(0, bottom - (shows == .name ? top : safe.top)))
                    : onSide ? CGRect(x: size.width * 0.54, y: safe.top, width: size.width * 0.46 - safe.trailing - 12, height: size.height - safe.top - safe.bottom)
                    : CGRect(x: 0, y: bottom - below, width: size.width, height: below)
                let room = onSide ? CGRect(x: safe.leading, y: top, width: hasPicture ? panel.minX - safe.leading : size.width * 0.5, height: size.height - top - safe.bottom)
                    : CGRect(x: 0, y: top, width: size.width, height: max(1, panel.minY - top))
                let width = min(room.width * (onSide ? 1.05 : size.width > size.height ? 0.62 : 0.86), room.height * 1.28)
                box = CGSize(width: width, height: width * 0.8)
                center = CGPoint(x: room.midX, y: room.midY + box.height * 0.04)
                step = onSide ? room.width * 0.62 : width * 0.6
                ground = 0; largest = .zero; underName = 3; underState = 20
            }
        }

        /// The size of its whole picture.
        func box(_ look: DeviceLook) -> CGSize {
            guard isUpright else { return box }
            return DeviceShape.of(look).picture(within: largest)
        }
        /// The middle of its picture, `place` computers away from the front, where it is `scale` as large.
        /// `step`: which picture of the turn it is. The device isn't in the middle of its picture, and facing you it is somewhere else: from left to right at `middle`.
        func center(_ look: DeviceLook, place: CGFloat = 0, scale: CGFloat = 1, step turn: Int = 0, middle: CGFloat = 0.5) -> CGPoint {
            let box = box(look), away = min(1, abs(place))
            guard isUpright else {
                // Beside the words it stays where it is. Above them it must not come too near.
                return CGPoint(x: center.x + place * step, y: center.y + box.height * (0.1 * away + (onSide ? 0 : DeviceArt.shift(look, step: turn))))
            }
            let device = DeviceShape.of(look).bounds, turned = CGFloat(turn) / CGFloat(DeviceArt.frames - 1), edge = turn == 0 ? device.maxY : DeviceArt.floor(look, step: turn) ?? device.maxY
            return CGPoint(x: size.width / 2 + place * step - (device.midX + (middle - device.midX) * turned - 0.5) * box.width * scale, y: ground - away * size.width * 0.14 - (edge - 0.5) * box.height * scale)
        }
    }

    private func stage(_ plan: Plan, _ rows: HomeList) -> some View {
        // Read here and not in the ForEach, which asks again on its own: with reduced motion the pictures of the view that fades away would jump to the new places.
        let isList = isList, showsRows = showsRows, atRest = atRest
        let size = plan.size, look = device?.look ?? .fallback, box = plan.box(look), center = plan.center(look, step: turn.step(of: device?.id), middle: turn.middle)
        let screen = DeviceArt.screen(look)
        let target = CGPoint(x: center.x + (screen.midX - 0.5) * box.width, y: center.y + (screen.midY - 0.5) * box.height)
        let zoom = inside ? max(plan.picture.width / (screen.width * box.width), plan.picture.height / (screen.height * box.height)) : 1

        return ZStack {
            ForEach(Array(devices.enumerated()), id: \.element.id) { i, item in
                let place = CGFloat(i - index) + pull, near = max(0, 1 - abs(place)), front = i == index
                // In a list everybody has a row, and only the one in front leaves it.
                let isRow = isList && (showsRows || !front), shown = stagePicture(item, turn: turn, away: i - index, inList: isList, atRest: atRest)
                let box = plan.box(item.look), scale = isRow ? rows.picture(item.look).width / box.width : 0.36 + 0.64 * near
                DevicePicture(image: shown.image, look: item.look, step: front ? turn.step(of: item.id) : 0, screen: viewer.pictures.on(item.id, item.system), size: shown.size, shadow: isRow ? rows.shadow(item.look, step: front ? turn.step(of: item.id) : 0, scale: scale) : nil)
                    .frame(width: box.width, height: box.height)
                    .pressable(front ? shown.image : nil, look: item.look, action: front && !isList && pull == 0 && !busy && !justLeft && !renaming && page == .home ? main(item).run : nil)
                    .scaleEffect(scale)
                    .opacity(isRow ? (showsRows && rows.slot > 0 ? item.rowOpacity : 0) : front && busy ? 1 : busy || page != .home ? (front ? 1 : 0) : plan.onSide ? near : 0.62 * max(0, min(1, 2 - abs(place))) + 0.38 * near)   // on its side there is no room for the others
                    .position(isRow ? rows.center(item.look, at: rows.middle(i, above: extras.above(i, devices))) : plan.center(item.look, place: place, scale: scale, step: front ? turn.step(of: item.id) : 0, middle: turn.middle))
                    .modifier(FollowsScroll(scroll: scroll, isOn: isRow))
                    .zIndex(near)
                    .accessibilityHidden(true)
            }
            if devices.isEmpty {
                let look = first == .welcome ? DeviceLook("laptop-slim-sand")! : account?.phase == .active ? .fallback : DeviceLook("desktop-studio-ceramic")!, box = plan.box(look)
                DevicePicture(image: DeviceArt.still(look), look: look, screen: viewer.pictures.on("", nil)).frame(width: box.width, height: box.height).position(plan.center(look)).opacity(first == .welcome ? 1 : 0.45).accessibilityHidden(true)
            }
        }
        .preparing(devices, around: index, reach: isList ? (atRest ? nil : 0) : 3)
        .frame(width: size.width, height: size.height)
        .scaleEffect(zoom, anchor: UnitPoint(x: target.x / size.width, y: target.y / size.height))
        .offset(x: inside ? plan.picture.midX - target.x : 0, y: inside ? plan.picture.midY - target.y : 0)
    }

    private func swipe(_ plan: Plan) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { drag in
                guard !busy, page == .home, !devices.isEmpty else { return }
                let moved = drag.translation.width / plan.step
                // Nothing further that way: it gives a little and comes back.
                pull = devices.indices.contains(index - (moved > 0 ? 1 : -1)) ? max(-1, min(1, moved)) : moved * 0.2
            }
            .onEnded { drag in
                let far = drag.predictedEndTranslation.width / plan.step
                withAnimation(Theme.settle) {
                    if abs(far) > 0.4, !busy, page == .home { step(far > 0 ? -1 : 1) }
                    pull = 0
                }
            }
    }

    private func step(_ by: Int) { if devices.indices.contains(index + by) { choose(devices[index + by].id) } }

    /// What a press on the button or on the device in front does.
    private func main(_ device: ViewerService.Device) -> MainAction { MainAction(device, account, viewer.problem(of: device), signIn: signIn) { open(device) } }
    /// Only what begins to open comes to the front, and nothing takes its place until that is over.
    private func open(_ device: ViewerService.Device) { if viewer.open(device) { chosen = device.id } }
    private func choose(_ id: String) { if viewer.opening == nil, viewer.session == nil { chosen = id } }

    // MARK: Name and button

    @ViewBuilder private func info(_ plan: Plan) -> some View {
        VStack(spacing: 0) {
            if let device {
                VStack(spacing: plan.underName) {
                    EditableName(device.name, "Rename \(device.name)", size: Theme.text(30), isTitle: true, isOn: device.isPaired, editing: $renaming) { viewer.rename(device, to: $0) }.id(device.id)
                    StageState(device: device, account: account, problem: viewer.problem(of: device))
                }
                .accessibilityElement(children: .contain)
                .accessibilityAdjustableAction { step($0 == .increment ? 1 : -1) }
                .padding(.bottom, plan.underState)
                VStack(spacing: 0) {
                    let main = main(device)
                    Button(main.name) { main.run?() }.buttonStyle(MainButton()).disabled(main.run == nil).onReturn(!renaming && !justLeft && !isCovered && page == .home) { if let device = self.device { self.main(device).run?() } }
                    if main.isSignIn { Button("Pair without an account") { open(device) }.buttonStyle(LinkButton()).padding(.top, 4) }
                    else { RemoveLink(viewer: viewer, device: device) }
                }
                // It would shine through the keyboard. It keeps its place, so nothing jumps.
                .opacity(renaming ? 0 : 1).animation(still ? nil : .easeOut(duration: 0.2), value: renaming)
                .disabled(renaming).accessibilityHidden(renaming)
                if !plan.isUpright { dots.padding(.top, 24) }
            } else if first == .welcome, let account { WelcomeWords(account: account)
            } else if account?.phase == .active, !viewer.isBlocked {
                PageTitle("Now your computer")
                PageNote("Get Tiptop there and sign in.\n\(TiptopLink.shown)")
                ShareLink(item: TiptopLink.address) { Text("Send link") }.buttonStyle(MainButton()).padding(.top, 24)
            } else {
                Text("No computers yet").font(.system(size: Theme.text(28), weight: .semibold)).multilineTextAlignment(Theme.isLarge ? .center : .leading)
                Text(emptyHelp).foregroundStyle(Theme.soft).multilineTextAlignment(.center).frame(maxWidth: 420).fixedSize(horizontal: false, vertical: true).padding(.top, 6).padding(.bottom, 20)
                if viewer.isBlocked { Button("Open Settings") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }.buttonStyle(MainButton()) }
                else if let account, account.phase != .active { Button("Sign in", action: signIn).buttonStyle(MainButton()) }
            }
        }
        .padding(.horizontal, 28)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { new in
            // The first time it is simply there.
            withAnimation(infoHeight == 0 || still ? nil : Theme.settle) { infoHeight = new }
        }
        .animation(nil, value: device?.id)
        .scrollsWhenLarge()
    }

    private var dots: some View {
        HStack(spacing: 8) {
            ForEach(devices) { Circle().fill(Theme.text).opacity($0.id == device?.id ? 0.55 : 0.16).frame(width: 7, height: 7) }
        }
        .opacity(devices.count > 1 ? 1 : 0).accessibilityHidden(true)
    }

    private var emptyHelp: String {
        if viewer.isBlocked { return "Tiptop Remote may not look for computers on this network. Turn on Local Network for it." }
        return switch account?.phase {
        case nil: "On the computer you want to open, turn on “Let my devices open this Mac” in Settings, then add a device there."
        default: "Sign in on each of your devices. They find each other by themselves."
        }
    }
}

// MARK: Face ID and PIN

/// How much room the words above the dots take.
@MainActor enum PINTitle {
    static let widest: CGFloat = 420, message: CGFloat = 17
    /// More than one short line without a message had: the message, and the second line of a long name.
    static func more(_ name: String, in width: CGFloat) -> CGFloat {
        let font = UIFont.systemFont(ofSize: Theme.body, weight: .semibold)
        let one = (NameWords.pin(name) as NSString).size(withAttributes: [.font: font]).width
        return 7 + (one > min(widest, width - 48) ? font.lineHeight : 0)
    }
}

private struct OpeningPanel: View {
    let viewer: ViewerService
    let name: String
    /// On a phone that lies on its side.
    let isWide: Bool
    /// How high all of it is, for the computer above it. Only measured with large text.
    @Binding var high: CGFloat
    @State private var words: CGFloat = 0
    @State private var keys: CGFloat = 0

    var body: some View {
        Group {
            if Theme.isLarge { large } else { asDrawn }
        }
        .buttonStyle(LinkButton())
        .padding(.horizontal, 24)
        .opacity(viewer.session == nil ? 1 : 0).disabled(viewer.session != nil)
    }

    /// A long name scrolls when there isn't room for all of it. The tries that are left, the keys and the ways out are always there.
    @ViewBuilder private var large: some View {
        if case .pin(let question) = viewer.stage {
            let words = Text(NameWords.pin(name)).fontWeight(.semibold).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { self.words = $0 }.scrollsWhenLarge()
            let wrong = WrongPIN(question: question).fixedSize(horizontal: false, vertical: true)
            let ways = ViewThatFits(in: .horizontal) { HStack(spacing: 12) { pinWays }; VStack(spacing: 0) { pinWays } }
            let field = PINField(label: NameWords.pin(name)) { viewer.answerPIN(.pin($0)) }
            Group {
                if isWide { HStack(spacing: 32) { VStack(spacing: 6) { words; wrong; ways }.frame(maxWidth: .infinity); field.fixedSize() } }
                else {
                    VStack(spacing: 10) {
                        words.frame(maxWidth: PINTitle.widest)
                        VStack(spacing: 10) { wrong; field; ways }.fixedSize(horizontal: false, vertical: true).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { keys = $0 }
                    }
                }
            }
            .onChange(of: self.words + 10 + keys, initial: true) { high = $1 }
        } else {
            asDrawn.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { high = $0 }.scrollsWhenLarge()
        }
    }
    @ViewBuilder private var pinWays: some View {
        Button("Use \(Biometric.name)") { viewer.answerPIN(.biometric) }
        Button("Cancel") { viewer.cancel() }.keyboardShortcut(.cancelAction)
    }

    private var asDrawn: some View {
        VStack(spacing: 6) {
            switch viewer.stage {
            case .pin(let question):
                VStack(spacing: 3) {
                    Text(NameWords.pin(name)).fontWeight(.semibold).multilineTextAlignment(.center).lineLimit(2).frame(maxWidth: PINTitle.widest).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                    // Its room is always there, so that the keys never move.
                    WrongPIN(question: question).frame(height: PINTitle.message)
                }
                .padding(.bottom, -3)
                PINField(label: NameWords.pin(name)) { viewer.answerPIN(.pin($0)) }
                HStack(spacing: 12) { pinWays }.padding(.top, 4)
            case .biometric:
                OpeningStep(words: NameWords.biometric(name)) {
                    Image(systemName: Biometric.name == "Touch ID" ? "touchid" : "faceid").font(.system(size: 44, weight: .thin)).foregroundStyle(Theme.soft).accessibilityHidden(true)
                } ways: { Button("Cancel") { viewer.cancel() }.keyboardShortcut(.cancelAction) }
            // The card with the code has its own way out.
            default: if viewer.codeCheck == nil { OpeningWait(stage: viewer.stage) { viewer.cancel() } }
            }
        }
    }
}
