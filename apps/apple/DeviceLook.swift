import SwiftUI
#if os(macOS)
import IOKit
#endif

enum DeviceKind: String, CaseIterable { case desktop, laptop, tower }

/// One of the device styles: up to 12 shapes for each kind, 5 finishes for each shape. The pictures come from design/devices/render.py.
struct DeviceLook: Hashable {
    var kind: DeviceKind
    var shape: String
    var finish: Finish

    enum Finish: String, CaseIterable, Identifiable {
        case bronze, graphite, sand, ceramic, olive
        var id: Self { self }
        var name: String { rawValue.capitalized }
        var swatch: Color {
            switch self {
            case .bronze: Color(hex: 0x96694A)
            case .graphite: Color(hex: 0x55514F)
            case .sand: Color(hex: 0xC9B8A3)
            case .ceramic: Color(hex: 0xEEEAE4)
            case .olive: Color(hex: 0x55523F)
            }
        }
    }

    typealias Shape = (id: String, name: String)
    /// Those that have pictures.
    static func shapes(_ kind: DeviceKind) -> [Shape] { drawn[kind] ?? [] }
    private static let drawn: [DeviceKind: [Shape]] = {
        let all: [DeviceKind: [Shape]] = [
            .desktop: [("studio", "Studio"), ("frame", "All-in-one"), ("wide", "Wide"), ("round", "Round"), ("duo", "Mini"), ("curved", "Curved"), ("two", "Two"), ("upright", "Upright"),
                       ("arena", "Gaming"), ("easel", "Easel"), ("desk", "Desk"), ("stack", "Stack")],
            .laptop: [("classic", "Classic"), ("slim", "Slim"), ("pro", "Pro"), ("power", "Power"), ("fold", "Tablet"), ("office", "Office"), ("arena", "Gaming"), ("tent", "Tent"),
                      ("slate", "Slate"), ("duo", "Two"), ("school", "School"), ("tough", "Tough")],
            .tower: [("classic", "Classic"), ("cube", "Cube"), ("glass", "Glass"), ("slim", "Slim"), ("mini", "Mini"), ("showcase", "Gaming"), ("office", "Office"), ("drum", "Round"),
                     ("station", "Station"), ("server", "Server"), ("rack", "Rack"), ("board", "Board")],
        ]
        let pictures = Set(DeviceArt.names.filter { $0.hasPrefix("s-") }.map { $0.split(separator: "-").dropFirst().prefix(2).joined(separator: "-") })
        return Dictionary(uniqueKeysWithValues: all.map { kind, shapes in (kind, shapes.filter { pictures.contains("\(kind.rawValue)-\($0.id)") }) })
    }()

    init(kind: DeviceKind, shape: String, finish: Finish) { self.kind = kind; self.shape = shape; self.finish = finish }

    /// From a device's own hint such as "laptop-pro", or a saved "laptop-pro-sand". Anything unknown is refused.
    init?(_ text: String?) {
        let parts = (text ?? "").split(separator: "-").map(String.init)
        guard parts.count >= 2, let kind = DeviceKind(rawValue: parts[0]), Self.shapes(kind).contains(where: { $0.id == parts[1] }) else { return nil }
        let usual: Finish = switch kind { case .desktop: .bronze; case .laptop: .sand; case .tower: .graphite }
        self.init(kind: kind, shape: parts[1], finish: parts.count > 2 ? Finish(rawValue: parts[2]) ?? usual : usual)
    }

    static let fallback = DeviceLook(kind: .desktop, shape: "studio", finish: .bronze)
    var hint: String { "\(kind.rawValue)-\(shape)" }
    var id: String { "\(hint)-\(finish.rawValue)" }

    #if os(macOS)
    /// The style that matches this Mac, sent to other devices so they can preselect it.
    static let thisMac: DeviceLook = {
        let name = (productName() ?? "").lowercased()
        let hint = if name.contains("macbook air") { "laptop-slim" } else if name.contains("macbook pro") { "laptop-pro" } else if name.contains("macbook") { "laptop-classic" }
            else if name.contains("imac") { "desktop-frame" } else if name.contains("mac mini") || name.contains("macmini") || name.contains("studio") { "desktop-duo" }
            else if name.contains("mac pro") || name.contains("macpro") { "tower-classic" } else { "desktop-studio" }
        return DeviceLook(hint)!
    }()

    /// "MacBook Pro (14-inch, 2021)" on Apple chips; "MacBookPro16,1" on Intel.
    private static func productName() -> String? {
        let product = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        if product != 0 {
            defer { IOObjectRelease(product) }
            if let data = IORegistryEntryCreateCFProperty(product, "product-name" as CFString, nil, 0)?.takeRetainedValue() as? Data {
                return String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
            }
        }
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var bytes = [UInt8](repeating: 0, count: size)
        guard size > 0, sysctlbyname("hw.model", &bytes, &size, nil, 0) == 0 else { return nil }
        // "MacBookPro16,1" → "MacBook Pro16,1", to match the names above.
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            .replacingOccurrences(of: "MacBookPro", with: "MacBook Pro").replacingOccurrences(of: "MacBookAir", with: "MacBook Air")
    }
    #endif
}

/// Loads the rendered pictures.
enum DeviceArt {
    static let frames = 16
    static let folder: URL = {
        #if DEBUG
        // To try others, before they are part of the app.
        if let other = ProcessInfo.processInfo.environment["TIPTOP_DEVICES"] { return URL(filePath: other, directoryHint: .isDirectory) }
        #endif
        return Bundle.main.resourceURL!.appending(path: "Devices")
    }()
    static var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".webp") }.map { String($0.dropLast(5)) } }
    /// 6 MB each, so not all that somebody looks through.
    private static let stills = cache(12), thumbnails = cache(60)
    private static func cache(_ most: Int) -> NSCache<NSString, CGImage> { let cache = NSCache<NSString, CGImage>(); cache.countLimit = most; return cache }

    /// Only if it was read already.
    static func ready(_ look: DeviceLook) -> CGImage? { stills.object(forKey: "\(look.id)-00" as NSString) }
    /// The list needs none of them.
    static func forgetStills() { stills.removeAllObjects() }
    static func still(_ look: DeviceLook) -> CGImage? { cached("\(look.id)-00", in: stills) }
    /// Reads them away from the main thread, so that they are there when somebody looks through the computers.
    static func prepare(_ looks: [DeviceLook]) async {
        // Whoever moves on quickly doesn't wait for those they passed.
        let reading = Task.detached(priority: .utility) { for look in looks where !Task.isCancelled { _ = still(look) } }
        await withTaskCancellationHandler { await reading.value } onCancel: { reading.cancel() }
    }
    static func thumbnail(_ look: DeviceLook) -> CGImage? { cached("s-\(look.id)", in: thumbnails) }
    private static func cached(_ name: String, in stills: NSCache<NSString, CGImage>) -> CGImage? {
        if let image = stills.object(forKey: name as NSString) { return image }
        guard let image = load(name) else { return nil }
        stills.setObject(image, forKey: name as NSString)
        return image
    }

    /// The device turning to face you. Large, so nobody keeps it longer than needed.
    static func turn(_ look: DeviceLook) async -> [CGImage] {
        await Task.detached(priority: .userInitiated) { (0..<frames).compactMap { load(String(format: "%@-%02d", look.id, $0)) } }.value
    }

    static func load(_ name: String) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(folder.appending(path: name + ".webp") as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}
