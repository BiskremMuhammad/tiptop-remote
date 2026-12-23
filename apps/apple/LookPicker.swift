import SwiftUI

/// Pick a shape, then a finish.
struct LookPicker: View {
    let device: ViewerService.Device
    let pick: (DeviceLook) -> Void
    let done: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("Look for \(device.name)").fontWeight(.semibold).lineLimit(1)
                Spacer()
                if !isNarrow { kinds; Spacer() }
                Button("Done", action: done).buttonStyle(LinkButton()).keyboardShortcut(.defaultAction)
            }
            if isNarrow { kinds }
            HStack(spacing: isNarrow ? 0 : 8) {
                ForEach(DeviceLook.shapes(device.look.kind), id: \.id) { shape in
                    let look = DeviceLook(kind: device.look.kind, shape: shape.id, finish: device.look.finish), on = look == device.look
                    Button { pick(look) } label: {
                        VStack(spacing: 4) {
                            if let image = DeviceArt.thumbnail(look) { Image(decorative: image, scale: 2).resizable().aspectRatio(1.25, contentMode: .fit) }
                            Text(shape.name).font(.system(size: isNarrow ? 12 : 13)).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(on ? Theme.text : Theme.soft)
                        }
                        .padding(isNarrow ? 4 : 8).frame(maxWidth: .infinity).background(on ? Theme.fill : .clear, in: .rect(cornerRadius: 16)).contentShape(.rect)
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            HStack(spacing: 14) {
                ForEach(DeviceLook.Finish.allCases) { finish in
                    let on = finish == device.look.finish
                    Button { pick(DeviceLook(kind: device.look.kind, shape: device.look.shape, finish: finish)) } label: {
                        Circle().fill(finish.swatch).overlay { Circle().strokeBorder(Theme.line) }.frame(width: 28, height: 28)
                            .padding(4).overlay { Circle().strokeBorder(Theme.accent, lineWidth: on ? 1.5 : 0) }
                    }
                    .buttonStyle(.plain).help(finish.name).accessibilityLabel(finish.name).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .padding(.horizontal, isNarrow ? 14 : 22).padding(.vertical, 18).frame(maxWidth: 720)
        .background(Theme.panel, in: .rect(cornerRadius: 22)).shadow(color: Theme.shadow, radius: 45, y: 20)
        .padding(.horizontal, isNarrow ? 12 : 24)
    }

    #if os(macOS)
    private let isNarrow = false
    #else
    @Environment(\.horizontalSizeClass) private var width
    private var isNarrow: Bool { width == .compact }
    #endif

    /// The app guesses the kind; this is for when it guessed wrong.
    private var kinds: some View {
        HStack(spacing: 2) {
            ForEach(DeviceKind.allCases, id: \.self) { kind in
                Button { if kind != device.look.kind { pick(DeviceLook(kind: kind, shape: DeviceLook.shapes(kind)[0].id, finish: device.look.finish)) } } label: {
                    Image(systemName: kind == .desktop ? "desktopcomputer" : kind == .laptop ? "laptopcomputer" : "macpro.gen3")
                        .font(.system(size: 13)).foregroundStyle(kind == device.look.kind ? Theme.text : Theme.soft).frame(width: max(36, Theme.tap + 8), height: max(26, Theme.choiceHeight - 4))
                        .background(kind == device.look.kind ? Theme.fill : .clear, in: .rect(cornerRadius: 9)).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityLabel(kind == .desktop ? "Screen" : kind == .laptop ? "Laptop" : "Tower").accessibilityAddTraits(kind == device.look.kind ? .isSelected : [])
            }
        }
    }
}
