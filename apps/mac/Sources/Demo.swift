#if DEBUG
import AppKit
import CoreVideo
import CryptoKit
import Network
import RemoteKit

/// TIPTOP_DEMO=1 (`make demo`) fills the app with pretend computers, so every screen can be seen and tested on one Mac. Debug builds only.
/// The connection, security and video are the real ones, over loopback; only the keys and the picture are pretend.
/// TIPTOP_DEMO=pin acts as if the Touch ID prompt was dismissed. The PIN is 246810.
@MainActor
struct Demo {
    let host: HostService, viewer: ViewerService, pin: PINStore, account: AccountService?

    private static weak var viewer: ViewerService?
    private static let mode = ProcessInfo.processInfo.environment["TIPTOP_DEMO"]
    static func ifAsked() throws -> Demo? { try mode == nil ? nil : Demo() }

    private init() throws {
        let folder = URL.temporaryDirectory.appending(path: "tiptop-demo-\(UUID().uuidString)")
        let secret = SymmetricKey(size: .bits256)
        let me = SoftKey(), mine = SoftKey(), usesPIN = Self.mode == "pin"
        pin = try PINStore(file: folder.appending(path: "pin"), sealingKey: secret)
        try pin.set("246810")
        try FileManager.default.copyItem(at: folder.appending(path: "pin"), to: folder.appending(path: "their-pin"))
        let theirPIN = try PINStore(file: folder.appending(path: "their-pin"), sealingKey: secret)
        let hosts = try PeerStore(file: folder.appending(path: "hosts.json")), trusted = try PeerStore(file: folder.appending(path: "devices.json"))
        _ = try trusted.trust(key: me.publicKey, name: "This Mac", deviceKey: mine.publicKey)
        host = HostService(key: mine, name: "This Mac", devices: try PeerStore(file: folder.appending(path: "own.json")), pin: pin)

        account = try AccountSetup.scene.map { try .pretend($0, viewerKey: me, deviceKey: mine, name: "This Mac", platform: .mac) }

        var found: [ViewerService.Nearby] = []
        for (name, look, paired) in [("MacBook Air", "laptop-slim", true), ("Studio Mac", "desktop-studio", true), ("Tower Mac", "tower-classic", false)] {
            let key = SoftKey()
            if paired { _ = try hosts.trust(key: key.publicKey, name: name, look: look) }
            let listener = try NWListener(using: NetworkStream.parameters, on: .any)
            listener.newConnectionHandler = { connection in
                _ = Task {
                    let stream = NetworkStream(connection)
                    try await stream.start()
                    let authenticator = HostAuthenticator(key: key, name: name, look: look, devices: trusted, pin: theirPIN) { _ in true }
                    let (channel, _) = try await authenticator.authenticate(stream)
                    try await Self.play(on: channel)
                }
            }
            listener.start(queue: .main)
            Self.listeners.append(listener)
            found.append(.init(id: Peer.id(of: key.publicKey), name: name, look: look) { listener.port.map { .hostPort(host: "127.0.0.1", port: $0) } })
        }
        viewer = ViewerService(key: SoftKey(me.key, refuses: usesPIN), deviceKey: mine, name: "This Mac", hosts: hosts, pin: pin, ownHostID: "")
        let viewer = viewer
        Self.viewer = viewer
        Task { try? await Task.sleep(for: .milliseconds(300)); viewer.pretend(found); await Self.act() }
    }
    private static var listeners: [NWListener] = []

    /// Plays TIPTOP_STEPS on our own window: "click:x,y type:123 wait:500 shot:name". A script outside takes the pictures.
    static func act() async {
        guard let steps = ProcessInfo.processInfo.environment["TIPTOP_STEPS"] else { return }
        try? await Task.sleep(for: .seconds(1))
        for step in steps.split(separator: " ") {
            let part = step.split(separator: ":", maxSplits: 1).map(String.init)
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.height > 300 }) else { print("no window"); continue }
            switch part[0] {
            case "size":
                let n = part[1].split(separator: ",").compactMap { Double($0) }
                window.setContentSize(NSSize(width: n[0], height: n[1]))
            case "click":
                let n = part[1].split(separator: ",").compactMap { Double($0) }, at = NSPoint(x: n[0], y: window.frame.height - n[1])
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    NSApp.sendEvent(NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
                    try? await Task.sleep(for: .milliseconds(30))
                }
            case "type":
                for digit in part[1] {
                    NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: String(digit), charactersIgnoringModifiers: String(digit), isARepeat: false, keyCode: 18)!)
                    try? await Task.sleep(for: .milliseconds(50))
                }
            // As if another device took the first computer off the account.
            case "remove": viewer.map { viewer in viewer.devices.first.map(viewer.remove) }
            case "wait": try? await Task.sleep(for: .milliseconds(Int(part[1]) ?? 0))
            case "shot":
                print("shot \(part[1]) \(window.windowNumber)"); fflush(stdout)
                try? await Task.sleep(for: .milliseconds(350))
            default: break
            }
        }
        NSApp.terminate(nil)
    }

    /// Slow warm bands, enough to see that the picture is alive.
    private nonisolated static func play(on channel: SecureChannel) async throws {
        let width = 1600, height = 1000
        let sender = VideoSender(encoder: try VideoEncoder(width: width, height: height), channel: channel)
        let painter = Task {
            var pool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, [kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height, kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pool)
            var time = 0.0
            while !Task.isCancelled {
                var buffer: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool!, &buffer)
                if let buffer {
                    CVPixelBufferLockBaseAddress(buffer, [])
                    let row = CVPixelBufferGetBytesPerRow(buffer), base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt32.self)
                    for y in 0..<height {
                        let wave = 0.5 + 0.5 * sin(Double(y) / 160 + time), color = UInt32(40 + 130 * wave) << 16 | UInt32(24 + 70 * wave) << 8 | UInt32(18 + 40 * wave) | 0xFF00_0000
                        (base + y * row / 4).update(repeating: color, count: width)
                    }
                    CVPixelBufferUnlockBaseAddress(buffer, [])
                    sender.submit(buffer)
                }
                time += 0.02
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
        defer { painter.cancel() }
        while true {
            let (type, payload) = try await channel.receive()
            switch type {
            case .videoAck: sender.confirm(try JSONDecoder().decode(VideoAck.self, from: payload).sequence)
            case .keyframeRequest: sender.requestKeyframe()
            case .videoRequest: try sender.use(try JSONDecoder().decode(VideoRequest.self, from: payload))
            case .ping: try channel.send(.pong, payload)
            default: break
            }
        }
    }
}

struct SoftKey: SigningKey {
    let key: P256.Signing.PrivateKey
    var refuses = false
    init(_ key: P256.Signing.PrivateKey = .init(), refuses: Bool = false) { self.key = key; self.refuses = refuses }
    var publicKey: Data { key.publicKey.x963Representation }
    func sign(_ message: Data, reason: String) async throws -> Data {
        // Long enough to see the Touch ID step.
        if !reason.isEmpty, !reason.hasPrefix("prove") { try? await Task.sleep(for: .seconds(2)) }
        if refuses || Task.isCancelled { throw IdentityError.cancelled }
        return try key.signature(for: message).rawRepresentation
    }
}

/// TIPTOP_COPY=<name> runs a separate copy with its own folder, port and software keys, so accounts can be tested with two "Macs" on one.
/// TIPTOP_FOLDER holds its files. With TIPTOP_HOSTING=1 it can be opened from the start. TIPTOP_STEPS works as in the demo.
struct SecondCopy {
    let name: String, folder: URL
    private static let environment = ProcessInfo.processInfo.environment
    static let ifAsked: SecondCopy? = environment["TIPTOP_COPY"].map {
        SecondCopy(name: $0.replacingOccurrences(of: "_", with: " "), folder: environment["TIPTOP_FOLDER"].map { URL(filePath: $0) } ?? .temporaryDirectory.appending(path: "tiptop-copy-\(UUID().uuidString)"))
    }
    static func key(_ file: String) throws -> (any SigningKey)? {
        guard let copy = ifAsked else { return nil }
        let url = copy.folder.appending(path: file)
        if let saved = try? Data(contentsOf: url) { return SoftKey(try .init(rawRepresentation: saved)) }
        let key = P256.Signing.PrivateKey()
        try FileManager.default.createDirectory(at: copy.folder, withIntermediateDirectories: true)
        try key.rawRepresentation.write(to: url)
        return SoftKey(key)
    }
    static var hosts: Bool { ifAsked != nil && environment["TIPTOP_HOSTING"] == "1" }
    @MainActor static func play() { if ifAsked != nil { Task { await Demo.act() } } }
}
#endif
