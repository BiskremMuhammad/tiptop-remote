#if DEBUG
import CoreVideo
import CryptoKit
import Foundation
import ImageIO
import Network
import RemoteKit
import os

/// Pretend computers inside the app itself, for the demo modes. The connection, security and video are the real ones, over loopback;
/// only the keys and the picture are pretend. Debug builds only.
@MainActor
enum DemoComputers {
    private static var listeners: [NWListener] = []

    /// One that was paired and is gone.
    static func gone(hosts: PeerStore) throws -> [ViewerService.Nearby] { _ = try hosts.trust(key: SoftKey().publicKey, name: "Old Mac", look: "desktop-studio", system: .mac); return [] }

    /// TIPTOP_WALLPAPERS=1: they have wallpapers, and send them as real computers do. Together with TIPTOP_DEVICES, until the app has pictures with black screens.
    nonisolated static let haveWallpapers = ProcessInfo.processInfo.environment["TIPTOP_WALLPAPERS"] != nil

    /// TIPTOP_COMPUTERS=8, or any other number: that many of them, some away and one new.
    private static let many = ProcessInfo.processInfo.environment["TIPTOP_COMPUTERS"].flatMap(Int.init).map { min(max($0, 0), 40) }
    private static let more: [(String, String, Bool, HostSystem)] = [
        ("Home server", "tower-mini", true, .windows), ("MacBook Air", "laptop-slim", true, .mac), ("MacBook Pro", "laptop-pro", true, .mac), ("Office PC", "desktop-curved", true, .windows),
        ("Studio Mac", "desktop-studio", true, .mac), ("Travel laptop", "laptop-classic", true, .windows), ("Workshop PC", "tower-classic", true, .windows), ("Attic Mac", "laptop-fold", false, .mac)]
    /// TIPTOP_LOOKS=laptop-tent,desktop-desk: these shapes, all paired, each named after its own.
    private static let shapes: [(String, String, Bool, HostSystem)]? = ProcessInfo.processInfo.environment["TIPTOP_LOOKS"].map { list in
        zip(list.split(separator: ",").map(String.init), 0...).map { look, i in (look.split(separator: "-").last!.capitalized, look, true, [.mac, .windows, .linux][i % 3]) }
    }
    /// TIPTOP_HEARD=<file>: the keys that reach the open computer, one in a line. On P there, somebody new asks for the account, and on O `asksHere` is called.
    private nonisolated static let heard = ProcessInfo.processInfo.environment["TIPTOP_HEARD"].map { URL(filePath: $0) }
    static weak var account: AccountService?
    static var asksHere: (() -> Void)?
    private nonisolated static func hear(_ type: MessageType, _ payload: Data) {
        guard let heard else { return }
        var line: String?
        if type == .releaseAll { line = "all up" }
        if type == .text { line = "text" }
        if type == .key, let key = try? JSONDecoder().decode(Key.self, from: payload) {
            line = "\(key.usage) \(key.down ? "down" : "up")"
            if key.down, key.usage == 0x13 { Task { @MainActor in account?.show(.request, name: "This one", platform: .mac) } }
            if key.down, key.usage == 0x12 { Task { @MainActor in asksHere?() } }
        }
        guard let line else { return }
        let before = (try? Data(contentsOf: heard)) ?? Data()
        try? (before + Data((line + "\n").utf8)).write(to: heard, options: .atomic)
    }
    private static let away = ["Studio Mac", "Travel laptop"]

    /// `viewers` and `pin` are what these computers trust; the paired ones are added to `hosts`.
    static func start(viewers: PeerStore, pin: PINStore, hosts: PeerStore) throws -> [ViewerService.Nearby] {
        let mac = HostSystem.mac, usual = [("MacBook Air", "laptop-slim", true, mac), haveWallpapers ? ("Office PC", "desktop-curved", true, .windows) : ("Studio Mac", "desktop-studio", true, mac), ("Tower Mac", "tower-classic", false, mac)]
        let all = shapes ?? many.map { many in (0..<many).map { more[$0 % more.count] }.enumerated().map { i, one in (i < more.count ? one.0 : "\(one.0) \(i / more.count + 1)", one.1, one.2, one.3) } } ?? usual
        return try all.map { name, look, paired, system in
            let key = SoftKey(), visits = WallpaperVisits(), isAway = many != nil && away.contains(where: name.hasPrefix)
            if haveWallpapers { visits.show(wallpaper(system)) }
            // With wallpapers they say it themselves on the first visit, as real ones do.
            if paired { _ = try hosts.trust(key: key.publicKey, name: name, look: look, system: haveWallpapers && !isAway ? nil : system) }
            // Paired, and away right now.
            if isAway { return .init(id: Peer.id(of: key.publicKey), name: name, look: look) { nil } }
            // An address that is kept free for examples, so nobody is there.
            if ProcessInfo.processInfo.environment["TIPTOP_DEMO"] == "silent" { return .init(id: Peer.id(of: key.publicKey), name: name, look: look) { .hostPort(host: "192.0.2.1", port: LocalService.port) } }
            let listener = try NWListener(using: NetworkStream.parameters, on: .any)
            listener.newConnectionHandler = { connection in
                _ = Task {
                    let stream = NetworkStream(connection)
                    try await stream.start()
                    let authenticator = HostAuthenticator(key: key, name: name, look: look, system: system, devices: viewers, pin: pin, visits: haveWallpapers ? visits : nil) { _ in ProcessInfo.processInfo.environment["TIPTOP_DEMO"] != "leaves" }
                    let (channel, _) = try await authenticator.authenticate(stream)
                    try await play(on: channel, heard: hear)
                }
            }
            listener.start(queue: .main)
            listeners.append(listener)
            // TIPTOP_ANNOUNCED=<name>: the new one announces itself under another name than its own.
            let announced = paired ? nil : ProcessInfo.processInfo.environment["TIPTOP_ANNOUNCED"]
            return .init(id: Peer.id(of: key.publicKey), name: announced ?? name, look: look) { listener.port.map { .hostPort(host: "127.0.0.1", port: $0) } }
        }
    }

    /// TIPTOP_DEMO=leaves: as with =forgotten, a new one says no, and the computer that couldn't be opened is then gone from the network too.
    static func leave(_ viewer: ViewerService) async {
        while viewer.opening == nil { try? await Task.sleep(for: .milliseconds(50)) }
        let id = viewer.opening
        while viewer.opening != nil { try? await Task.sleep(for: .milliseconds(50)) }
        try? await Task.sleep(for: .seconds(1))
        if let id { viewer.pretendGone(id) }
    }

    /// Stripes from top to bottom, so that it is easy to see whether they stay straight on a screen that turns.
    private static func wallpaper(_ system: HostSystem) -> WallpaperFile? {
        // A real picture instead of the stripes.
        if let path = ProcessInfo.processInfo.environment["TIPTOP_WALLPAPERS"], path.hasPrefix("/"), let source = CGImageSourceCreateWithURL(URL(filePath: path) as CFURL, nil),
           let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1280] as CFDictionary) { return WallpaperFile(image) }
        let size = CGSize(width: 1280, height: 800)
        guard let context = CGContext(data: nil, width: 1280, height: 800, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        for stripe in 0..<16 {
            let light = 0.35 + 0.4 * Double(stripe % 2) + 0.01 * Double(stripe)
            context.setFillColor(system == .mac ? CGColor(srgbRed: light, green: light * 0.6, blue: 0.3, alpha: 1) : CGColor(srgbRed: 0.1, green: light * 0.7, blue: light, alpha: 1))
            context.fill(CGRect(x: CGFloat(stripe) * size.width / 16, y: 0, width: size.width / 16, height: size.height))
        }
        return context.makeImage().flatMap(WallpaperFile.init)
    }

    /// Where the demo keeps what they sent. Nil without wallpapers.
    static func store(_ folder: URL, _ key: SymmetricKey, _ hosts: PeerStore) -> WallpaperStore? {
        guard haveWallpapers else { return nil }
        let name = "tiptop-demo", defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return WallpaperStore(folder: folder.appending(path: "Wallpapers"), sealingKey: key, hosts: hosts, settings: WallpaperSettings(defaults))
    }

    /// TIPTOP_PICTURE=<file>: the open computer shows that instead of the bands, stretched to its screen.
    nonisolated static func picture(_ width: Int, _ height: Int) -> [UInt32]? {
        guard let path = ProcessInfo.processInfo.environment["TIPTOP_PICTURE"], let source = CGImageSourceCreateWithURL(URL(filePath: path) as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        var all = [UInt32](repeating: 0xFF00_0000, count: width * height)
        all.withUnsafeMutableBytes {
            CGContext(data: $0.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?
                .draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return all
    }

    /// Another display of the pretend computer: one still colour, and a lighter square in its middle.
    nonisolated private static func blank(_ width: Int, _ height: Int, shade: Int) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, []); defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue).map {
            $0.setFillColor(shade == 1 ? CGColor(srgbRed: 0.16, green: 0.23, blue: 0.3, alpha: 1) : CGColor(srgbRed: 0.27, green: 0.34, blue: 0.25, alpha: 1))
            $0.fill(CGRect(x: 0, y: 0, width: width, height: height))
            $0.setFillColor(CGColor(srgbRed: 0.98, green: 0.97, blue: 0.95, alpha: 1))
            $0.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        }
        return buffer
    }

    /// Slow warm bands, enough to see that the picture is alive, and a square wherever the pointer is.
    nonisolated static func play(on channel: SecureChannel, heard: @escaping @Sendable (MessageType, Data) -> Void = { _, _ in }) async throws {
        let width = 1600, height = 1000
        // TIPTOP_DISPLAYS=2, or 3: so many, the third one upright. The second is as large as the first one here, only darker.
        let count = ProcessInfo.processInfo.environment["TIPTOP_DISPLAYS"].flatMap(Int.init) ?? 1
        let desk = [(0, 0, 1600, 1000), (-1600, 200, 1600, 1000), (1600, -300, 1000, 1600)].prefix(max(1, count)).enumerated().map { Display(id: DisplayID(UInt32($0) + 1)!, x: $1.0, y: $1.1, width: $1.2, height: $1.3) }
        if count > 1 { try channel.send(.displays, json: Displays(displays: desk)) }
        let shown = OSAllocatedUnfairLock(initialState: 0)
        let sender = VideoSender(encoder: try VideoEncoder(width: width, height: height), channel: channel, display: desk[0].id)
        // The small pictures of the others are what they show when they are chosen.
        let maker = PreviewMaker { key in
            guard let place = Int(key), let buffer = blank(desk[place].width, desk[place].height, shade: place) else { return nil }
            return Preview.still(of: buffer)
        }
        let small = PreviewAnswers(maker: maker, video: sender, channel: channel) { id in (desk.firstIndex { $0.id == id }.map(String.init), false) }
        defer { small.stop() }
        let pointer = OSAllocatedUnfairLock(initialState: (x: 0.5, y: 0.5, down: false))
        let picture = picture(width, height)
        let painter = Task {
            var pool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, [kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height, kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pool)
            var time = 0.0
            while !Task.isCancelled {
                var buffer: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool!, &buffer)
                if let buffer {
                    CVPixelBufferLockBaseAddress(buffer, [])
                    let row = CVPixelBufferGetBytesPerRow(buffer) / 4, base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt32.self)
                    if let picture { picture.withUnsafeBufferPointer { for y in 0..<height { (base + y * row).update(from: $0.baseAddress! + y * width, count: width) } } }
                    else { for y in 0..<height {
                        let wave = 0.5 + 0.5 * sin(Double(y) / 160 + time), color = UInt32(40 + 130 * wave) << 16 | UInt32(24 + 70 * wave) << 8 | UInt32(18 + 40 * wave) | 0xFF00_0000
                        (base + y * row).update(repeating: color, count: width)
                    } }
                    let at = pointer.withLock { $0 }, x = Int(at.x * Double(width - 24)), y = Int(at.y * Double(height - 24))
                    for line in y..<y + 24 { (base + line * row + x).update(repeating: at.down ? 0xFFFF_B070 : picture == nil ? 0xFFF5_EEE7 : 0xFF24_1D19, count: 24) }
                    CVPixelBufferUnlockBaseAddress(buffer, [])
                    if shown.withLock({ $0 }) == 0 { sender.submit(buffer) }
                }
                time += 0.02
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
        defer { painter.cancel() }
        let folder = URL.temporaryDirectory.appending(path: "tiptop-pretend-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = FileTransfers(channel: channel, isHost: true, inbox: folder) { _ in }
        defer { files.close() }
        // As if somebody had copied a file there.
        if let copied = ProcessInfo.processInfo.environment["TIPTOP_COPIED"] { files.copied([URL(filePath: copied)]) }
        @Sendable func inside(_ value: Double) -> Double { value.isFinite ? max(0, min(1, value)) : 0 }
        while true {
            let (type, payload) = try await channel.receive()
            switch type {
            case .videoAck: sender.confirm(try JSONDecoder().decode(VideoAck.self, from: payload).sequence)
            case .keyframeRequest: sender.requestKeyframe()
            case .videoRequest: try sender.use(try JSONDecoder().decode(VideoRequest.self, from: payload))
            // TIPTOP_LATE=300: it answers that many milliseconds late.
            case .ping:
                if let late = ProcessInfo.processInfo.environment["TIPTOP_LATE"].flatMap(Int.init) { Task { try? await Task.sleep(for: .milliseconds(late)); try? channel.send(.pong, payload) } }
                else { try channel.send(.pong, payload) }
            case .pointer:
                let to = try JSONDecoder().decode(Pointer.self, from: payload)
                pointer.withLock { ($0.x, $0.y) = (inside(to.x), inside(to.y)) }
            // TIPTOP_STUCK=1: it never comes, nor an answer.
            case .showDisplay where count > 1 && ProcessInfo.processInfo.environment["TIPTOP_STUCK"] == nil:
                if let id = ShowDisplay.read(payload)?.id, let place = desk.firstIndex(where: { $0.id == id }), place != shown.withLock({ $0 }), let first = blank(desk[place].width, desk[place].height, shade: place) {
                    shown.withLock { $0 = place }
                    try sender.show(id, width: desk[place].width, height: desk[place].height, image: first)
                }
            case .previewRequest where count > 1: if let id = PreviewRequest.read(payload)?.id, desk.contains(where: { $0.id == id }) { small.wish(id) }
            case .button:
                let press = try JSONDecoder().decode(Button.self, from: payload)
                pointer.withLock { $0 = (inside(press.x), inside(press.y), press.down) }
            default: _ = try files.receive(type, payload)
            }
            heard(type, payload)
        }
    }
}

struct SoftKey: SigningKey {
    let key: P256.Signing.PrivateKey
    var refuses = false
    /// The system's real question comes first. Only that: the key stays a pretend one.
    var asks = false
    init(_ key: P256.Signing.PrivateKey = .init(), refuses: Bool = false, asks: Bool = false) { self.key = key; self.refuses = refuses; self.asks = asks }
    /// Kept in a file, so a copy of the app stays the same device.
    init(file: URL) throws {
        if let saved = try? Data(contentsOf: file) { self.init(try .init(rawRepresentation: saved)); return }
        self.init()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try key.rawRepresentation.write(to: file)
    }
    /// Both keys of a copy of the app, each in its file.
    @MainActor static func keys(viewer: URL, device: URL) throws -> DeviceKeys {
        try DeviceKeys(viewer: SoftKey(file: viewer), device: SoftKey(file: device)) {
            let new = (viewer: SoftKey(), device: SoftKey())
            return .init(viewer: new.viewer, device: new.device) { counts in
                try new.viewer.key.rawRepresentation.write(to: viewer); try new.device.key.rawRepresentation.write(to: device)
                counts()
            }
        }
    }
    var publicKey: Data { key.publicKey.x963Representation }
    func sign(_ message: Data, reason: String) async throws -> Data {
        if asks, await !ThisDevice.ownerIsHere(reason) { throw IdentityError.cancelled }
        // Long enough to see the Touch ID step.
        if !reason.isEmpty, !reason.hasPrefix("prove") { try? await Task.sleep(for: .seconds(2)) }
        if refuses || Task.isCancelled { throw IdentityError.cancelled }
        return try key.signature(for: message).rawRepresentation
    }
}
#endif
