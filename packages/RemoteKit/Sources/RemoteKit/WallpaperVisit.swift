import Foundation

// A visit: a connection of its own that carries a wallpaper and nothing else, and never becomes an opened one. See "Wallpaper" in PROTOCOL.md.

enum WallpaperPieces {
    static let piece = 16_384, filled = 65_536
    /// Filled up with zeros, so that somebody on the line learns only the rough size.
    static func fill(_ file: Data) -> Data { file + Data(count: total(file.count) - file.count) }
    static func total(_ size: Int) -> Int { (size + filled - 1) / filled * filled }
    static func count(_ size: Int) -> Int { total(size) / piece }
}

/// On the computer whose wallpaper it is: the file to show, and who is fetching it right now.
/// The app puts the file here beforehand. A visit only reads it, so nobody can make this computer do anything.
public final class WallpaperVisits: @unchecked Sendable {
    static let most = 2, mostPictures = 10
    /// Of the time for one visit, for a picture that isn't ready yet, because the computer has only just started.
    static let untilReady = Duration.seconds(10)
    let longest: Duration
    /// For each confirmation. Nobody has to be asked for one.
    let patience: Duration

    /// What ends the waiting for a picture.
    private enum News { case ready(WallpaperFile?), heard, tooLate }

    private let lock = NSLock()
    private let now: @Sendable () -> ContinuousClock.Instant, sleep: @Sendable (Duration) async throws -> Void
    /// The outer nil: not ready yet. The inner one: there is none to show.
    private var file: WallpaperFile??
    private var waiting: [UUID: AsyncStream<News>.Continuation] = [:]
    private var visitors: [(key: Data, stream: any ByteStream)] = []
    /// When each device got a picture, for the last hour.
    private var given: [Data: [ContinuousClock.Instant]] = [:]

    public convenience init() { self.init(longest: .seconds(60)) }
    init(longest: Duration = .seconds(60), patience: Duration = .seconds(15), now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) { self.longest = longest; self.patience = patience; self.now = now; self.sleep = sleep }

    /// Nil when there is none, or when the owner doesn't want it shown. Until the first call visits wait a little for it, and then fail.
    public func show(_ file: WallpaperFile?) {
        lock.withLock {
            self.file = .some(file)
            for one in waiting.values { one.yield(.ready(file)) }
        }
    }

    /// Nil also while it isn't ready.
    var shown: WallpaperFile? { lock.withLock { file ?? nil } }

    /// There was none, and now the owner wants one shown: visits wait for it again. One that is there stays.
    public func prepare() { lock.withLock { if case .some(.none) = file { file = nil } } }

    /// Ends the visits of all devices that aren't on the list any more. Call it whenever one is removed.
    public func leaveUntrusted(_ devices: PeerStore) { end { devices.peer(withKey: $0) == nil } }
    public func endAll() { end { _ in true } }

    private func end(_ isOver: (Data) -> Bool) {
        for visitor in lock.withLock({ visitors }) where isOver(visitor.key) { visitor.stream.close() }
    }

    /// Everything from the wallpaperRequest to the last confirmation. Reads nothing of the PIN and changes no list.
    func serve(_ channel: SecureChannel, _ stream: any ByteStream, _ payload: Data, key host: Data, devices: PeerStore, mayGoOn: () async -> Bool) async throws {
        let request: WallpaperRequest = try payload.decoded()
        guard request.have.map({ $0.count == 32 }) ?? true else { throw ChannelError.malformed }
        guard let known = devices.peer(withKey: request.key) else { throw try deny(channel, .unknownDevice) }
        guard let deviceKey = known.deviceKey, isValid(request.signature, of: Proof.wallpaper(channel.transcript, host: host), by: deviceKey) else {
            throw try deny(channel, .badSignature)
        }
        guard await mayGoOn() else { throw StreamError.closed }
        guard begin(known.key, stream) else { throw StreamError.closed }
        defer { lock.withLock { visitors.removeAll { $0.stream === stream } } }

        let (ready, first) = try await whatIsShown(channel)
        var pending = first
        // Removed while we were getting here, or it has another device key now.
        guard isStillKnown(known, devices) else { throw StreamError.closed }
        guard let file = ready else { return try channel.send(.wallpaper, json: WallpaperAnswer()) }
        guard file.fingerprint != request.have else { return try channel.send(.wallpaper, json: WallpaperAnswer(fingerprint: file.fingerprint)) }
        guard mayHavePicture(known.key) else { throw StreamError.closed }

        try channel.send(.wallpaper, json: WallpaperAnswer(fingerprint: file.fingerprint, size: file.data.count))
        let bytes = WallpaperPieces.fill(file.data)
        for piece in 0..<WallpaperPieces.count(file.data.count) {
            guard isStillKnown(known, devices) else { throw StreamError.closed }
            let start = piece * WallpaperPieces.piece
            try channel.send(.wallpaperData, bytes.subdata(in: start..<(start + WallpaperPieces.piece)))
            let (type, payload) = try await closing(stream, after: patience) { [pending] in
                if let pending { try await pending.value } else { try await channel.receive() }
            }
            pending = nil
            guard type == .wallpaperAck else { throw ChannelError.unexpected(type) }
            guard try payload.decoded(as: WallpaperAck.self).pieces == piece + 1 else { throw ChannelError.malformed }
        }
    }

    /// Waits a little for a picture that is still being made. Never starts making one. Meanwhile the device has nothing to say, but it may
    /// hang up, so somebody listens. That can't be stopped, so its result is the next message: `pending`.
    private func whatIsShown(_ channel: SecureChannel) async throws -> (file: WallpaperFile?, pending: Task<(type: MessageType, payload: Data), any Error>?) {
        let (news, tell) = AsyncStream.makeStream(of: News.self), id = UUID()
        let known: WallpaperFile?? = lock.withLock {
            if file == nil { waiting[id] = tell }
            return file
        }
        if let known { return (known, nil) }
        defer { lock.withLock { waiting[id] = nil } }
        let pending = Task {
            defer { tell.yield(.heard) }
            return try await channel.receive()
        }
        let timer = Task { [sleep] in
            try await sleep(Self.untilReady)
            tell.yield(.tooLate)
        }
        defer { timer.cancel() }
        switch await news.first(where: { _ in true }) {
        case .ready(let file): return (file, pending)
        case .heard: throw ChannelError.unexpected(try await pending.value.type)
        case .tooLate: throw AuthError.timedOut
        // Cancelled.
        case nil: throw StreamError.closed
        }
    }

    private func isStillKnown(_ known: Peer, _ devices: PeerStore) -> Bool { devices.peer(withKey: known.key)?.deviceKey == known.deviceKey }

    /// Two at a time, and one for each device.
    private func begin(_ key: Data, _ stream: any ByteStream) -> Bool {
        lock.withLock {
            guard visitors.count < Self.most, !visitors.contains(where: { $0.key == key }) else { return false }
            visitors.append((key, stream))
            return true
        }
    }

    /// Counts it at once: a visit cut off at the end has the picture too.
    private func mayHavePicture(_ key: Data) -> Bool {
        lock.withLock {
            let now = self.now()
            given = given.compactMapValues { times in let recent = times.filter { now - $0 < .seconds(3600) }; return recent.isEmpty ? nil : recent }
            guard given[key, default: []].count < Self.mostPictures else { return false }
            given[key, default: []].append(now)
            return true
        }
    }

    private func deny(_ channel: SecureChannel, _ reason: DenialReason) throws -> Error {
        try channel.send(.denied, json: Denied(reason: reason))
        return AuthError.denied(reason)
    }
}

/// How a visit ended, for `WallpaperStore.take`.
public enum WallpaperNews: Sendable {
    /// An older version.
    case notOffered
    /// There is none to show, or its owner turned that off.
    case nothing
    /// The picture this device has already. The bar of a Windows PC may have changed without it.
    case same(hasLightBar: Bool)
    /// That computer doesn't know this device. Never a reason to forget the computer.
    case unknownHere
    case picture(WallpaperNew)
}

/// Whole, but nobody looked at it yet.
public struct WallpaperNew: Sendable { let parcel: WallpaperParcel }

/// On the device that shows it. It gets the device key and never the key that asks for a fingerprint, so it can't ask for one by mistake.
public struct WallpaperVisitor: Sendable {
    /// Asked for each visit, because it can become another one.
    let viewerKey: @Sendable () -> Data
    let deviceKey: any SigningKey, timeout: Duration
    /// For each answer. It is longer than the computer waits for a picture that isn't ready yet.
    let patience: Duration

    /// `viewerKey` is only the public one.
    public init(viewerKey: @escaping @Sendable () -> Data, deviceKey: any SigningKey, timeout: Duration = WallpaperVisitor.longest, patience: Duration = .seconds(15)) {
        self.viewerKey = viewerKey; self.deviceKey = deviceKey; self.timeout = timeout; self.patience = patience
    }
    init(viewerKey: Data, deviceKey: any SigningKey, timeout: Duration = WallpaperVisitor.longest, patience: Duration = .seconds(15)) {
        self.init(viewerKey: { viewerKey }, deviceKey: deviceKey, timeout: timeout, patience: patience)
    }
    public static let longest = Duration.seconds(60)

    /// By the same ways as an opening, and only once it has proved to be `host`. `timeout` is for everything, from connecting on.
    /// Always closes the stream. Cancelling the task ends the visit at once. `have` came from this same computer. Of what `hosts` knows
    /// about it, only its system changes.
    func visit(_ ways: Ways, host: Peer, have: Data?, hosts: PeerStore? = nil) async throws -> WallpaperNews {
        let end = ContinuousClock.now + timeout
        return try await visit(ways.prove(.known(host.key, name: host.name), hosts: hosts, patience: patience), have, until: end)
    }

    /// For a connection that is there already.
    func visit(_ stream: any ByteStream, host: Peer, have: Data?, hosts: PeerStore? = nil) async throws -> WallpaperNews {
        let end = ContinuousClock.now + timeout
        return try await visit(ProvedHost.hear(stream, .known(host.key, name: host.name), hosts: hosts, limit: patience), have, until: end)
    }

    private func visit(_ proved: ProvedHost, _ have: Data?, until end: ContinuousClock.Instant) async throws -> WallpaperNews {
        defer { proved.stream.close() }
        let left = end - .now
        guard left > .zero else { throw AuthError.timedOut }
        return try await withTaskCancellationHandler {
            try await closing(proved.stream, after: left) { try await fetch(proved, have) }
        } onCancel: { proved.stream.close() }
    }

    private func answer(_ channel: SecureChannel, _ stream: any ByteStream) async throws -> (type: MessageType, payload: Data) {
        try await closing(stream, after: patience) { try await channel.receive() }
    }

    private func fetch(_ proved: ProvedHost, _ have: Data?) async throws -> WallpaperNews {
        let stream = proved.stream, channel = proved.channel, host = proved.host
        guard host.wallpaper == true else { return .notOffered }

        let signature = try await deviceKey.sign(Proof.wallpaper(channel.transcript, host: host.key), reason: "")
        try channel.send(.wallpaperRequest, json: WallpaperRequest(key: viewerKey(), signature: signature, have: have))
        let answer: WallpaperAnswer
        switch try await self.answer(channel, stream) {
        case (.wallpaper, let payload): answer = try payload.decoded()
        case (.denied, let payload):
            let reason = try payload.decoded(as: Denied.self).reason
            guard reason == .unknownDevice else { throw AuthError.denied(reason) }
            return .unknownHere
        case (let type, _): throw ChannelError.unexpected(type)
        }

        // A sign belongs to a picture that follows, and the bar to a picture.
        guard answer.size != nil || answer.sign == nil, answer.fingerprint != nil || answer.lightBar == nil else { throw ChannelError.malformed }
        // Left out means light, as Windows itself has it.
        let hasLightBar = answer.lightBar != false
        guard let fingerprint = answer.fingerprint else {
            guard answer.size == nil else { throw ChannelError.malformed }
            return .nothing
        }
        guard fingerprint.count == 32 else { throw ChannelError.malformed }
        if fingerprint == have {
            guard answer.size == nil else { throw ChannelError.malformed }
            return .same(hasLightBar: hasLightBar)
        }
        guard let size = answer.size, (1...WallpaperFile.largest).contains(size) else { throw ChannelError.malformed }
        if let sign = answer.sign { guard (1...WallpaperSign.largest).contains(sign), sign < size else { throw ChannelError.malformed } }

        var bytes = Data(capacity: WallpaperPieces.total(size))
        for piece in 1...WallpaperPieces.count(size) {
            let (type, payload) = try await self.answer(channel, stream)
            guard type == .wallpaperData else { throw ChannelError.unexpected(type) }
            guard payload.count == WallpaperPieces.piece else { throw ChannelError.malformed }
            bytes.append(payload)
            try channel.send(.wallpaperAck, json: WallpaperAck(pieces: piece))
        }
        return .picture(WallpaperNew(parcel: WallpaperParcel(fingerprint: fingerprint, size: size, sign: answer.sign, hasLightBar: hasLightBar, bytes: bytes)))
    }
}
