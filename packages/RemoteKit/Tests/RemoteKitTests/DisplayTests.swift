import Foundation
import Testing
@testable import RemoteKit

/// packages/protocol/vectors/displays-v1.json, which the Rust code reads too.
@Suite struct DisplayTests {
    typealias Object = [String: Any]

    @Test func displaysAreReadAsEverywhere() throws {
        let file = URL(filePath: #filePath).appending(path: "../../../../protocol/vectors/displays-v1.json").standardized
        let all = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? Object)
        func check(_ group: String, _ kind: String, _ count: Int, _ read: (Object, Data) throws -> (any Encodable)?) throws {
            let examples = try #require((all[group] as? Object)?[kind] as? [Object])
            #expect(examples.count == count)
            for example in examples {
                let name = try #require(example["name"] as? String), text = try #require(example["message"] as? String)
                let said = try read(example, Data(text.utf8)).map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) as? NSDictionary }
                #expect(said == example["says"].map { $0 as? NSDictionary }, "\(group) \(kind): \(name)")
            }
        }
        try check("lists", "good", 6) { Displays.read($1) }
        try check("lists", "ignored", 33) { Displays.read($1) }
        try check("choices", "good", 4) { ShowDisplay.read($1) }
        try check("choices", "ignored", 11) { ShowDisplay.read($1) }
        func message(_ example: Object, _ payload: Data) throws -> (any Encodable)? {
            switch MessageType(rawValue: try #require(example["type"] as? UInt8)) {
            case .videoConfig: try? payload.decoded(as: VideoConfig.self)
            case .pointer: try? payload.decoded(as: Pointer.self)
            case .button: try? payload.decoded(as: Button.self)
            case .scroll: try? payload.decoded(as: Scroll.self)
            default: throw ChannelError.malformed
            }
        }
        try check("messages", "good", 12, message)
        try check("messages", "refused", 32, message)
    }

    /// packages/protocol/vectors/previews-v1.json, which the Rust code reads too.
    @Test func smallPicturesAreReadAsEverywhere() throws {
        let file = URL(filePath: #filePath).appending(path: "../../../../protocol/vectors/previews-v1.json").standardized
        let all = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? Object)
        func check(_ group: String, _ kind: String, _ count: Int, _ read: (String) throws -> NSDictionary?) throws {
            let examples = try #require((all[group] as? Object)?[kind] as? [Object])
            #expect(examples.count == count)
            for example in examples {
                let name = try #require(example["name"] as? String), said = try read(#require(example["message"] as? String))
                #expect(said == example["says"] as? NSDictionary, "\(group) \(kind): \(name)")
            }
        }
        func request(_ text: String) -> NSDictionary? { PreviewRequest.read(Data(text.utf8)).map { ["id": $0.id.number] } }
        try check("requests", "good", 4, request)
        try check("requests", "ignored", 10, request)
        func answer(_ text: String) throws -> NSDictionary? {
            let payload = try #require(Data(base64Encoded: text))
            // Also when it is a part of something bigger.
            let part = (Data([1, 2]) + payload).dropFirst(2)
            #expect(Preview.read(part) == Preview.read(payload))
            guard let preview = Preview.read(payload) else { return nil }
            guard let picture = preview.picture, let size = Preview.size(of: picture) else {
                #expect(preview.payload == payload.prefix(4))
                return ["id": preview.id.number]
            }
            #expect(preview.payload == payload)
            return ["id": preview.id.number, "width": size.width, "height": size.height]
        }
        try check("answers", "good", 7, answer)
        try check("answers", "failing", 9, answer)
        try check("answers", "ignored", 4, answer)
    }

    /// A viewer asks every computer that sent a list. One that makes no pictures says nothing, and the click after it still counts.
    @Test func aMacThatMakesNoPicturesGoesOn() async throws {
        let (near, far) = try await connectedPair()
        async let v = SecureChannel.connect(over: near)
        async let h = SecureChannel.accept(over: far)
        let (viewer, host) = try await (v, h)
        try viewer.send(.previewRequest, json: PreviewRequest(id: DisplayID(2)!))
        try viewer.send(.button, Data("click".utf8))
        let next = try await host.receive(skipping: MessageType.notAnsweredByMac)
        #expect(next.type == .button && next.payload == Data("click".utf8))
        try host.send(.pong)
        #expect(try await viewer.receive().type == .pong, "No picture either")
        viewer.close()
    }
}
