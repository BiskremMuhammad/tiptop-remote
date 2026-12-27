import Foundation

/// Wire messages. The byte values and JSON field names are a cross-platform contract:
/// change them only together with packages/protocol/PROTOCOL.md.
public enum MessageType: UInt8, Sendable {
    case hostAuth = 1, pairRequest = 2, pairConfirm = 3, unlock = 4, accepted = 5, denied = 6
    case pinRequest = 7, pinChallenge = 8, pinProof = 9, pinWrong = 10
    case videoConfig = 16, videoFrame = 17, videoAck = 18, keyframeRequest = 19, videoRequest = 20, noPicture = 21
    case pointer = 32, button = 33, scroll = 34, key = 35, releaseAll = 36, clipboard = 37, text = 38
    case ping = 48, pong = 49
    case filesCopied = 64, fileRequest = 65, fileOffer = 66, fileAck = 67, fileData = 68, fileStop = 69
    /// Only on a visit, see "Wallpaper" in PROTOCOL.md. Never in an opened connection.
    case wallpaperRequest = 80, wallpaper = 81, wallpaperData = 82, wallpaperAck = 83
}

/// `look` says what kind of computer it is, so the viewer can draw it. Only a hint.
/// `wallpaper`: it answers visits. `system`: also only for drawing.
public struct HostAuth: Codable, Sendable { public var name: String; public var key: Data; public var signature: Data; public var look: String?; public var wallpaper: Bool?; public var system: HostSystem? }
extension HostAuth {
    public init(from decoder: any Decoder) throws {
        let from = try decoder.container(keyedBy: CodingKeys.self)
        name = try from.decode(String.self, forKey: .name)
        key = try from.decode(Data.self, forKey: .key)
        signature = try from.decode(Data.self, forKey: .signature)
        look = try from.decodeIfPresent(String.self, forKey: .look)
        wallpaper = try from.decodeIfPresent(Bool.self, forKey: .wallpaper)
        system = HostSystem.read(from, .system)
    }
}
public struct PairRequest: Codable, Sendable { public var name: String; public var key: Data }
/// `deviceKey` signs PIN requests later. `pin` keeps the owner's one PIN the same on every device.
public struct PairConfirm: Codable, Sendable { public var signature: Data; public var deviceKey: Data?; public var pin: PINRecord? }
public struct Unlock: Codable, Sendable { public var key: Data; public var signature: Data; public var deviceKey: Data?; public var pin: PINRecord? }
public struct Accepted: Codable, Sendable { public var pin: PINRecord? }

public struct PINRequest: Codable, Sendable { public var key: Data; public var signature: Data }
public struct PINChallenge: Codable, Sendable { public var salt: Data; public var rounds: Int }
public struct PINProof: Codable, Sendable { public var proof: Data }
public struct PINWrong: Codable, Sendable { public var left: Int }

/// `key` is the viewer key, but the device key signs. `have`: fingerprint of the wallpaper it has from this computer.
struct WallpaperRequest: Codable { var key: Data; var signature: Data; var have: Data? }
/// No `fingerprint`: there is none to show. No `size` next to one: it is the one you have. `sign` and `lightBar` mean something only for a Windows PC. No `lightBar`: it is light.
struct WallpaperAnswer: Codable { var fingerprint: Data?; var size: Int?; var sign: Int?; var lightBar: Bool? }
struct WallpaperAck: Codable { var pieces: Int }

public struct Clipboard: Codable, Sendable {
    public static let limit = 1_000_000
    public var text: String
    public init(text: String) { self.text = text }
}

public enum DenialReason: String, Codable, Sendable { case unknownDevice, pairingClosed, declined, badSignature, pinNotSet, pinLocked }
public struct Denied: Codable, Sendable { public var reason: DenialReason }

/// What the viewer can show, best first. Names this version doesn't know are skipped.
public struct VideoRequest: Codable, Sendable {
    public var codecs: [String]
    public init(codecs: [String]) { self.codecs = codecs }
}

/// Why the host can't show its screen. It closes the connection after this. A reason this version doesn't know counts as `failed`.
public struct NoPicture: Codable, Sendable {
    public var reason: String
    public init(isAllowed: Bool) { reason = isAllowed ? "failed" : "notAllowed" }
    public var isAllowed: Bool { reason != "notAllowed" }
}

public struct VideoConfig: Codable, Sendable, Equatable {
    public var codec: String
    public var width: Int
    public var height: Int
    public var parameterSets: [Data]
}

/// Binary, not JSON: seq u32 | flags u8 (bit 0 = keyframe) | length-prefixed NAL units.
public struct VideoFrame: Sendable {
    public var sequence: UInt32
    public var isKeyframe: Bool
    public var data: Data

    public init(sequence: UInt32, isKeyframe: Bool, data: Data) {
        self.sequence = sequence; self.isKeyframe = isKeyframe; self.data = data
    }

    public init?(payload: Data) {
        guard payload.count > 5 else { return nil }
        let bytes = Data(payload)
        sequence = bytes.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
        isKeyframe = bytes[4] & 1 == 1
        data = Data(bytes.dropFirst(5))
    }

    public var payload: Data {
        var out = Data(capacity: data.count + 5)
        withUnsafeBytes(of: sequence.bigEndian) { out.append(contentsOf: $0) }
        out.append(isKeyframe ? 1 : 0)
        out.append(data)
        return out
    }
}

public struct VideoAck: Codable, Sendable {
    public var sequence: UInt32
    public init(sequence: UInt32) { self.sequence = sequence }
}

/// Positions are fractions of the shared display, origin top left.
public struct Pointer: Codable, Sendable {
    public var x: Double, y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

/// button: 0 left, 1 right, 2 middle, then extra buttons.
public struct Button: Codable, Sendable {
    public var x: Double, y: Double, button: Int, down: Bool, clicks: Int, modifiers: Modifiers
    public init(x: Double, y: Double, button: Int, down: Bool, clicks: Int, modifiers: Modifiers) {
        self.x = x; self.y = y; self.button = button; self.down = down; self.clicks = clicks; self.modifiers = modifiers
    }
}

public struct Scroll: Codable, Sendable {
    public var dx: Double, dy: Double, precise: Bool, modifiers: Modifiers
    public init(dx: Double, dy: Double, precise: Bool, modifiers: Modifiers) {
        self.dx = dx; self.dy = dy; self.precise = precise; self.modifiers = modifiers
    }
}

/// `usage` is a USB HID keyboard-page usage, so every platform means the same physical key.
public struct Key: Codable, Sendable {
    public var usage: UInt16, down: Bool, isRepeat: Bool, modifiers: Modifiers
    public init(usage: UInt16, down: Bool, isRepeat: Bool, modifiers: Modifiers) {
        self.usage = usage; self.down = down; self.isRepeat = isRepeat; self.modifiers = modifiers
    }
}

/// What an on-screen keyboard typed: characters, not keys, so the host's keyboard language doesn't matter.
public struct Typed: Codable, Sendable, Equatable {
    public static let limit = 4096
    public var text: String
    public init(text: String) { self.text = text }

    /// As many messages as it takes, without cutting a character in two.
    public static func parts(_ text: String) -> [Typed] {
        var parts: [Typed] = [], part = "", size = 0
        for character in text {
            let bytes = character.utf8.count
            guard bytes <= limit else { continue }
            if size + bytes > limit { parts.append(Typed(text: part)); part = ""; size = 0 }
            part.append(character)
            size += bytes
        }
        return part.isEmpty ? parts : parts + [Typed(text: part)]
    }

    /// What may be typed of it: nothing that would act as a key.
    public var characters: [Character] {
        guard text.utf8.count <= Self.limit else { return [] }
        var plain = String.UnicodeScalarView()
        plain.append(contentsOf: text.unicodeScalars.filter { $0.properties.generalCategory != .control && !(0xF700...0xF8FF).contains($0.value) })
        return Array(String(plain))
    }
}

public struct Modifiers: OptionSet, Codable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let shift = Modifiers(rawValue: 1), control = Modifiers(rawValue: 2), option = Modifiers(rawValue: 4)
    public static let command = Modifiers(rawValue: 8), capsLock = Modifiers(rawValue: 16), function = Modifiers(rawValue: 32)
}
