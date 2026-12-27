import Foundation
import os

/// A key that `DeviceKeys` can put another one in the place of. Everybody holds this one, and nobody the key behind it.
public final class RenewableKey: SigningKey {
    private let now: OSAllocatedUnfairLock<any SigningKey>
    init(_ key: any SigningKey) { now = OSAllocatedUnfairLock(initialState: key) }
    public var publicKey: Data { now.withLock { $0 }.publicKey }
    public func sign(_ message: Data, reason: String) async throws -> Data { try await now.withLock { $0 }.sign(message, reason: reason) }
    fileprivate func become(_ key: any SigningKey) { now.withLock { $0 = key } }
}

/// The two keys by which others know this device.
///
/// They stay the same for as long as the device is in use, but for one case: somebody else's account had this device on its list. That account
/// can put it back there for as long as it is the same device, so it becomes a new one. `renew` is the only exception to the rule that a key that was
/// there is never replaced by a new one, and it only runs after the person pressed the button. See ACCOUNT.md, "The new keys on a Mac or iPhone".
@MainActor public final class DeviceKeys {
    /// Two keys that nobody knows yet, and what keeps both of them. That calls `counts` as soon as the old ones will never be used again.
    public struct Fresh {
        let viewer, device: any SigningKey, keep: (_ counts: () -> Void) throws -> Void
        public init(viewer: any SigningKey, device: any SigningKey, keep: @escaping (_ counts: () -> Void) throws -> Void) {
            self.viewer = viewer; self.device = device; self.keep = keep
        }
    }
    public let viewer, device: RenewableKey
    private let fresh: () throws -> Fresh

    public init(viewer: any SigningKey, device: any SigningKey, fresh: @escaping () throws -> Fresh) {
        self.viewer = RenewableKey(viewer); self.device = RenewableKey(device); self.fresh = fresh
    }

    /// `viewer` and `device`: the names of the keys in `storage`.
    public convenience init(viewer: String, device: String, in storage: any KeyStorage, chip: any Chip) throws {
        let known = try EnclaveKey(device, in: storage, protection: .deviceOnly, chip: chip)
        self.init(viewer: try EnclaveKey(viewer, in: storage, protection: .userPresence, chip: chip), device: known) {
            let newViewer = try chip.newSigningKey(.userPresence), newDevice = try chip.newSigningKey(.deviceOnly)
            return Fresh(viewer: try EnclaveKey(newViewer, protection: .userPresence, chip: chip), device: try EnclaveKey(newDevice, protection: .deviceOnly, chip: chip)) {
                try storage.replace([viewer: newViewer, device: newDevice], counts: $0)
            }
        }
    }

    /// This device becomes a new one, and the old keys are gone. `forget` takes away everybody who was paired by hand, in both directions: they know
    /// it by the old keys.
    ///
    /// It can fail or be cut off anywhere, and is right again when it is done once more. Nothing has happened while the chip makes the keys. The
    /// others go before the keys do, so nobody stays on a list who can't get in any more. Then both keys change at once, so a new one is never used
    /// beside an old one. It can still fail after that, and then this is the new device already.
    public func renew(_ forget: () throws -> Void) throws {
        let new = try fresh()
        try forget()
        try new.keep { viewer.become(new.viewer); device.become(new.device) }
    }
}
