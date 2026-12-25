import LocalAuthentication
import RemoteKit
import SwiftUI

/// What to call the device in your hands, and asking for its owner.
enum ThisDevice {
    #if os(macOS)
    static let name = "Mac"
    #else
    @MainActor static var name: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }
    #endif

    /// Someone holding an unlocked device must not be able to give themselves a way back in.
    static func ownerIsHere(_ reason: String) async -> Bool {
        OwnQuestion.begin()
        defer { OwnQuestion.end() }
        let context = LAContext()
        defer { context.invalidate() }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: OwnQuestion.text(reason))) == true
    }
}
