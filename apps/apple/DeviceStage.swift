import Observation
import SwiftUI

/// No press effect: the picture itself moves.
struct StillButton: ButtonStyle { func makeBody(configuration: Configuration) -> some View { configuration.label } }

struct DevicePicture: View {
    let image: CGImage?
    var body: some View {
        ZStack(alignment: .bottom) {
            GeometryReader { space in
                Ellipse().fill(Theme.shadow).frame(width: space.size.width * 0.72, height: space.size.height * 0.17).blur(radius: 34)
                    .position(x: space.size.width / 2, y: space.size.height * 0.895)
            }
            if let image { Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit) }
        }
    }
}

/// Plays the device turning to face you, and back.
@MainActor @Observable
final class TurnPlayer {
    private var frames: [CGImage] = []
    private var look: DeviceLook?
    private var frame = 0
    @ObservationIgnored private var playing: Task<Void, Never>?

    func image(for look: DeviceLook) -> CGImage? { look == self.look && frames.indices.contains(frame) ? frames[frame] : DeviceArt.still(look) }

    func face(_ look: DeviceLook, still: Bool) {
        playing?.cancel()
        playing = Task {
            let loaded = await DeviceArt.turn(look)
            guard !Task.isCancelled, loaded.count == DeviceArt.frames else { return }
            self.look = look; frames = loaded; frame = 0
            if still { frame = loaded.count - 1 } else { await play(to: loaded.count - 1) }
        }
    }
    func finished() async { await playing?.value }
    func goBack() {
        playing?.cancel()
        playing = Task {
            await play(to: 0)
            if !Task.isCancelled { frames = []; look = nil }   // tens of megabytes; not needed while idle
        }
    }
    private func play(to end: Int) async {
        while frame != end, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(34))
            if !Task.isCancelled { frame += frame < end ? 1 : -1 }
        }
    }
}
