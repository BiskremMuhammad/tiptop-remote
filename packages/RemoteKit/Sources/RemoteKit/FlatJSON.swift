import Foundation

/// Whether this is one flat JSON object in the strict form that `ACCOUNT.md` asks of entries and records.
///
/// JSON readers differ in what they forgive: how deep it nests, a name used twice, odd letters in a name. An entry
/// that one device takes and another refuses would freeze the account for good, and only a device key is needed to
/// write one. So this looks at the bytes by hand, the same way on every platform, before any reader does.
/// `packages/account/src/flat.rs` is its twin: change them together.
func isFlatJSON(_ json: Data) -> Bool {
    guard String(bytes: json, encoding: .utf8) != nil else { return false }
    var reader = FlatReader(json: [UInt8](json))
    return reader.object()
}

extension Data {
    /// Reads an entry or a record. Nil unless its form is exactly right.
    func readStrictly<T: Decodable>(as type: T.Type = T.self) -> T? {
        guard isFlatJSON(self) else { return nil }
        let decoder = JSONDecoder()
        decoder.dataDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer(), text = try container.decode(String.self)
            // Foundation forgives stray bits at the end of base64. The other platforms don't.
            guard let data = Data(base64Encoded: text), data.base64EncodedString() == text else { throw DecodingError.dataCorruptedError(in: container, debugDescription: "not base64") }
            return data
        }
        return try? decoder.decode(type, from: self)
    }
}

private struct FlatReader {
    let json: [UInt8]
    var at = 0

    mutating func object() -> Bool {
        guard expect("{") else { return false }
        var names: Set<[UInt8]> = []
        while true {
            guard expect("\"") else { return false }
            let name = Array(run { (65...90).contains($0) || (97...122).contains($0) })
            guard !name.isEmpty, names.insert(name).inserted, expect("\":"), value() else { return false }
            switch next() {
            case UInt8(ascii: ","): continue
            case UInt8(ascii: "}"): return at == json.count
            default: return false
            }
        }
    }

    private mutating func value() -> Bool {
        switch next() {
        case UInt8(ascii: "\""): return text()
        case UInt8(ascii: "t"): return expect("rue")
        case UInt8(ascii: "f"): return expect("alse")
        case UInt8(ascii: "n"): return expect("ull")
        case UInt8(ascii: "-"): return number().map { $0 != [48] } ?? false
        case .some(48...57): at -= 1; return number() != nil
        default: return false
        }
    }

    /// A whole number that fits 64 bits whatever its digits are.
    private mutating func number() -> [UInt8]? {
        let digits = Array(run(Self.isDigit))
        return digits == [48] || (1...18).contains(digits.count) && digits[0] != 48 ? digits : nil
    }

    /// The rest of a text, after its first quote.
    private mutating func text() -> Bool {
        while let byte = next() {
            switch byte {
            case UInt8(ascii: "\""): return true
            case UInt8(ascii: "\\"):
                switch next() {
                case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"), UInt8(ascii: "b"), UInt8(ascii: "f"), UInt8(ascii: "n"), UInt8(ascii: "r"), UInt8(ascii: "t"): continue
                case UInt8(ascii: "u"):
                    guard let a = next(), let b = next(), let c = next(), let d = next(), [a, b, c, d].allSatisfy(Self.isHex) else { return false }
                    // Half a character. Readers don't agree on what to make of one.
                    if a == UInt8(ascii: "d") || a == UInt8(ascii: "D"), !(48...55).contains(b) { return false }
                default: return false
                }
            case 0...0x1f: return false
            default: continue
            }
        }
        return false
    }

    private mutating func next() -> UInt8? {
        guard at < json.count else { return nil }
        defer { at += 1 }
        return json[at]
    }

    private mutating func expect(_ text: StaticString) -> Bool {
        text.withUTF8Buffer { bytes in
            guard json[at...].starts(with: bytes) else { return false }
            at += bytes.count
            return true
        }
    }

    private mutating func run(_ fits: (UInt8) -> Bool) -> ArraySlice<UInt8> {
        let run = json[at...].prefix(while: fits)
        at = run.endIndex
        return run
    }

    private static func isDigit(_ byte: UInt8) -> Bool { (48...57).contains(byte) }
    private static func isHex(_ byte: UInt8) -> Bool { isDigit(byte) || (65...70).contains(byte) || (97...102).contains(byte) }
}
