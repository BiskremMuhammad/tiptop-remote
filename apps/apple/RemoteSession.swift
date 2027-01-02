import AVFoundation
import Observation
import RemoteKit
import SwiftUI

/// One open device. Leaving ends it; opening again asks again.
@MainActor @Observable
final class RemoteSession {
    let name: String
    private(set) var hasPicture = false
    private(set) var isSlow = false
    /// Draws the picture and turns the person's hands into messages. Each platform has its own.
    let screen: RemoteScreenView
    let clipboard: ClipboardSync
    let files: SharedFiles
    let controls = SessionControls()
    let displays: SessionDisplays

    /// The first one is there.
    @ObservationIgnored var onPicture: (() -> Void)?
    @ObservationIgnored var onEnd: ((OpeningProblem?) -> Void)?
    @ObservationIgnored private let channel: SecureChannel
    @ObservationIgnored private let meter = Meter()
    @ObservationIgnored private var reader: Task<Void, Never>?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var activity: (any NSObjectProtocol)?
    @ObservationIgnored private var idle: IdleClose?
    @ObservationIgnored private var ended = false
    var isOver: Bool { ended }
    @ObservationIgnored private var patience = Patience()
    @ObservationIgnored private var slowness = Slowness()
    @ObservationIgnored private let whole = WholePicture()
    @ObservationIgnored private let glass = Glass()

    init(channel: SecureChannel, name: String) {
        self.channel = channel; self.name = name
        displays = SessionDisplays(channel: channel)
        screen = RemoteScreenView(channel: channel, controls: controls, displays: displays)
        clipboard = ClipboardSync(channel: channel, sendsCurrent: true)
        files = SharedFiles(channel: channel, computer: name)
        screen.start(clipboard)
        // After the clipboard was made, which sends at once what was copied before.
        #if os(macOS)
        clipboard.shared = { [controls] in controls.used?(.clipboard) }
        #endif
        files.moved = { [controls] in controls.used?(.files) }
        displays.chose = { [controls] in controls.used?(.secondDisplay) }
        controls.choiceChanged = { [displays] in displays.isChoiceOpen = $0 }
        displays.live = { [screen] in if #available(macOS 14.4, iOS 17.4, *) { screen.renderer.displayedPixelBuffer() } else { nil } }
        idle = IdleClose { [weak self] reason in
            // A big file may take longer than the person stays. It asks again in a few seconds.
            guard let self, reason == nil || !files.isBusy else { return }
            end(reason)
        }
        // The other computer gives up on a device that is silent for 20 seconds. So also while a menu is open, and in a window nobody sees.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Viewing another computer")
        let ticker = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(ticker, forMode: .common)
        self.ticker = ticker
        read()
    }

    func leave() { end(nil) }

    private func end(_ reason: OpeningProblem?) {
        guard !ended else { return }
        ended = true
        // Behind the lock nobody is told anything.
        let reason = channel.isShut ? nil : reason
        ticker?.invalidate()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        idle?.stop()
        clipboard.stop()
        files.close()
        // Open ones hold this session.
        controls.closeAll()
        controls.shortcuts = nil
        controls.choiceChanged = nil
        displays.stop()
        screen.stop()
        channel.close()
        reader?.cancel()
        onEnd?(reason)
    }

    #if os(iOS)
    /// The app was left. The connection stays, and nothing can be seen, done or copied through it until `comeBack`.
    func goBehindLock() {
        guard !ended else { return }
        // First everything is let go over there.
        screen.isBehindLock = true
        channel.isShut = true
        clipboard.isBehindLock = true
        displays.isBehindLock = true
        files.isBehindLock = true
        glass.isDark = true
        screen.clear()
    }
    /// Only after the lock has opened.
    func comeBack() {
        guard !ended, channel.isShut else { return }
        // Of the pictures meanwhile nothing was kept, so only a whole one can be shown.
        _ = whole.isNeeded()
        glass.isDark = false
        channel.isShut = false
        try? channel.send(.keyframeRequest)
        clipboard.isBehindLock = false
        displays.isBehindLock = false
        files.isBehindLock = false
        screen.isBehindLock = false
    }
    #endif

    private func read() {
        let first = screen.renderer, transfers = files.transfers
        reader = Task.detached(priority: .userInitiated) { [channel, meter, whole, glass, weak self] in
            var assembler = VideoAssembler()
            var shown = false, renderer = first
            /// Everything changes with its first picture, not before.
            var next: VideoConfig?
            do {
                while true {
                    let (type, payload) = try await channel.receive()
                    switch type {
                    case .videoConfig:
                        let config = try JSONDecoder().decode(VideoConfig.self, from: payload)
                        try assembler.configure(config)
                        next = config
                        await self?.displays.begun(config.display)
                    case .videoFrame:
                        guard let frame = VideoFrame(payload: payload) else { throw ChannelError.malformed }
                        if glass.isDark { try channel.send(.videoAck, json: VideoAck(sequence: frame.sequence)); continue }
                        if renderer.status == .failed { meter.countFailure() }
                        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
                            renderer.flush()
                            // Also when it was a whole one that failed, and the next one is here already.
                            let isNeeded = whole.isNeeded()
                            if isNeeded, !frame.isKeyframe { try channel.send(.keyframeRequest) }
                        }
                        if frame.isKeyframe { whole.came() }
                        if !whole.isMissing, next == nil || frame.isKeyframe, let sample = try assembler.sample(frame) {
                            if let config = next { next = nil; renderer = await self?.turn(to: config) ?? renderer }
                            glass.show(sample, on: renderer)
                            if !shown { shown = true; await self?.pictureArrived() }
                        }
                        try channel.send(.videoAck, json: VideoAck(sequence: frame.sequence))
                    case .noPicture:
                        let why = try JSONDecoder().decode(NoPicture.self, from: payload)
                        await self?.end(why.isAllowed ? .noPicture : .pictureNotAllowed)
                        return
                    case .pong: meter.countPong(payload)
                    case .displays: await self?.displays.receive(payload)
                    case .preview: await self?.displays.receivePicture(payload)
                    // What was copied there while this app was locked never arrives here.
                    case .clipboard where channel.isShut: break
                    case .clipboard: await self?.clipboard.receive(try JSONDecoder().decode(Clipboard.self, from: payload))
                    default: guard try transfers.receive(type, payload) else { throw ChannelError.unexpected(type) }
                    }
                }
            } catch {
                await self?.end(.ended)
            }
        }
    }

    private func pictureArrived() { hasPicture = true; onPicture?() }
    /// Before the first picture goes there. Another display has a renderer of its own, so that the old picture stays until the new one can be seen.
    private func turn(to config: VideoConfig) -> AVSampleBufferVideoRenderer {
        let size = CGSize(width: config.width, height: config.height), display = config.display
        guard displays.isOther(display) else {
            screen.setPictureSize(size)
            displays.sees(display)
            return screen.renderer
        }
        return screen.change(to: size) { [displays] in displays.sees(display) }
    }

    private func tick() {
        let isDark = glass.isDark, isStuck = !isDark && screen.renderer.status == .failed
        // On a still screen no other picture comes by itself.
        // Nothing is shown behind the lock, so nothing is missing there.
        if !isDark {
            switch whole.look(at: channel, isStuck: isStuck) {
            case .ask: try? channel.send(.keyframeRequest)
            case .giveUp: return end(.noPicture)
            case .wait: break
            }
        }
        // Asking forgets it, so always ask.
        let hasFailed = meter.hasFailed()
        switch patience.look(at: channel, hasPicture: hasPicture, isFailing: !isDark && (isStuck || hasFailed || whole.isMissing)) {
        case .noPicture?: return end(.noPicture)
        case .noAnswer?: return end(.stoppedAnswering)
        case nil: break
        }
        try? channel.send(.ping, Meter.stamp())
        let newest = meter.newest(), slow = slowness.look(roundTrip: newest.roundTrip, silence: newest.silence)
        // It would be said aloud.
        if slow != isSlow, !isDark { isSlow = slow }
    }
}

/// Until the first picture is there, over the screen that the camera went into.
struct WayOut: View {
    let session: RemoteSession
    @State private var shows = false
    var body: some View {
        VStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text("Waiting for \(session.name)’s screen").font(.system(size: Theme.text(15))).multilineTextAlignment(Theme.isLarge ? .center : .leading)
            Button("Leave") { session.leave() }.buttonStyle(LinkButton()).keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 24).padding(.top, 16).padding(.bottom, 8).background(Theme.panel, in: .rect(cornerRadius: 18)).shadow(color: Theme.shadow, radius: 18, y: 8)
        .opacity(shows ? 1 : 0)
        // Most pictures are there before anybody could press it.
        .task { try? await Task.sleep(for: .seconds(1)); withAnimation(.easeOut(duration: 0.25)) { shows = true } }
    }
}

/// In the bar above the picture: nothing while all is well.
struct SlowConnection: View {
    let session: RemoteSession
    private static let words = "Slow connection"
    var body: some View {
        ZStack { if session.isSlow { Text(Self.words).font(.system(size: Theme.bar)).lineLimit(1).foregroundStyle(Theme.soft).transition(.opacity) } }
            .animation(.easeOut(duration: 0.25), value: session.isSlow)
            .onChange(of: session.isSlow) { if session.isSlow { AccessibilityNotification.Announcement(Self.words).post() } }
    }
}

/// What lies between the pictures that come and the screen. Dark, it lets none through, also not one that was just being read.
private final class Glass: @unchecked Sendable {
    private let lock = NSLock()
    private var dark = false
    var isDark: Bool {
        get { lock.withLock { dark } }
        set { lock.withLock { dark = newValue } }
    }
    func show(_ sample: CMSampleBuffer, on renderer: AVSampleBufferVideoRenderer) { lock.withLock { if !dark { renderer.enqueue(sample) } } }
}

/// How long the answers take, and whether the system could show the pictures.
private final class Meter: @unchecked Sendable {
    private let lock = NSLock()
    private var failures = 0
    private var roundTrip: Duration?
    private var answered = ContinuousClock.now

    static func stamp() -> Data { withUnsafeBytes(of: DispatchTime.now().uptimeNanoseconds) { Data($0) } }
    /// The system couldn't show a picture.
    func countFailure() { lock.withLock { failures += 1 } }
    /// Whether that happened since the last time this was asked.
    func hasFailed() -> Bool { lock.withLock { defer { failures = 0 }; return failures > 0 } }
    func countPong(_ payload: Data) {
        guard payload.count == 8 else { return }
        let sent = payload.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }, now = DispatchTime.now().uptimeNanoseconds
        if now > sent { lock.withLock { roundTrip = .nanoseconds(Int64(clamping: now - sent)); answered = .now } }
    }
    /// Of the newest answer, and how long ago that came.
    func newest() -> (roundTrip: Duration?, silence: Duration) { lock.withLock { (roundTrip, ContinuousClock.now - answered) } }
}

/// "Alt works as Command": on a Windows keyboard, Alt sits where Command does on a Mac.
enum KeySwap {
    static let setting = "altIsCommand"
    static var isOn: Bool { UserDefaults.standard.bool(forKey: setting) }
    static func swap(_ usage: UInt16) -> UInt16 {
        switch usage { case 0xE2: 0xE3; case 0xE3: 0xE2; case 0xE6: 0xE7; case 0xE7: 0xE6; default: usage }
    }
}
