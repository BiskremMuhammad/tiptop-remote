import SwiftUI

/// Pick a shape, then a finish, and whether its own wallpaper shows. When there isn't room for all of it, the shapes scroll.
struct LookPicker: View {
    let device: ViewerService.Device
    let pictures: RealWallpapers
    let isNarrow: Bool
    /// The line at the bottom of phones without a button needs more air above it.
    var hasHomeBar = true
    let pick: (DeviceLook) -> Void
    let done: () -> Void

    private var shapes: [DeviceLook.Shape] { DeviceLook.shapes(device.look.kind) }
    private var size: Size { Size(shapes: shapes.count, isNarrow: isNarrow, hasHomeBar: hasHomeBar, hasSwitch: Self.hasSwitch(device, pictures)) }

    /// One that was never opened has no wallpaper here, so there is nothing to switch.
    private static func hasSwitch(_ device: ViewerService.Device, _ pictures: RealWallpapers) -> Bool { pictures.hasSwitches && device.isPaired }
    /// How high it is when there is `room` for it.
    static func height(_ device: ViewerService.Device?, _ pictures: RealWallpapers, isNarrow: Bool, hasHomeBar: Bool = true, room: CGFloat) -> CGFloat {
        guard let device else { return 0 }
        let size = Size(shapes: DeviceLook.shapes(device.look.kind).count, isNarrow: isNarrow, hasHomeBar: hasHomeBar, hasSwitch: hasSwitch(device, pictures))
        return size.all - size.shapes + size.list(room: room - (size.all - size.shapes))
    }

    /// The designer's measures, from top to bottom.
    private struct Size {
        static let between: CGFloat = 4, colours: CGFloat = 30
        /// The words here get no larger than in a bar, and a row grows a little with its name.
        static let largerName: CGFloat = 3
        let shape: CGFloat
        let columns: Int, shapes: CGFloat, hasSwitch: Bool
        let top: CGFloat, kinds: CGFloat, underKinds: CGFloat, underShapes: CGFloat, bottom: CGFloat
        /// Of the row with the switch: above its line, and the row itself.
        let overLine: CGFloat = 14, row: CGFloat

        @MainActor init(shapes count: Int, isNarrow: Bool, hasHomeBar: Bool, hasSwitch: Bool) {
            shape = 85.5 + (Theme.isLarge ? Self.largerName * 1.2 : 0)
            // One row while they fit, as large as in several.
            columns = count <= 5 ? max(1, count) : isNarrow ? 3 : 6
            let rows = CGFloat((max(1, count) + columns - 1) / columns)
            shapes = rows * shape + (rows - 1) * Self.between
            self.hasSwitch = hasSwitch
            #if os(macOS)
            kinds = 30
            #else
            kinds = 42
            #endif
            (top, underKinds, underShapes, bottom) = isNarrow ? (20, 14, 18, hasHomeBar ? 38 : 22) : (16, 12, 14, 22)
            // Together with its line, 53 more than without.
            row = bottom + 53 - 2 * overLine - 1
        }
        /// Where not all of them fit, the top of the next row shows that there are more. The list never ends between a picture and its name.
        func list(room: CGFloat) -> CGFloat {
            let all = shapes, between = Self.between
            guard room < all else { return all }
            let peek: CGFloat = 34, rows = ((room - peek) / (shape + between)).rounded(.down)
            return rows >= 1 ? rows * (shape + between) + peek : room >= shape ? shape : max(0, min(room, 45))
        }
        var all: CGFloat { top + kinds + underKinds + shapes + underShapes + Self.colours + bottom + (hasSwitch ? 53 : 0) }
    }

    private struct WholeRows: Layout {
        let size: Size
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            CGSize(width: proposal.width ?? 0, height: size.list(room: proposal.height ?? size.shapes))
        }
        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            for one in subviews { one.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
        }
    }

    var body: some View {
        let size = self.size
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                kinds(size.kinds)
                Spacer(minLength: 0)
                Button("Done", action: done).buttonStyle(LinkButton(inBar: true)).keyboardShortcut(.defaultAction)
            }
            .frame(height: size.kinds)
            grid(size).padding(.top, size.underKinds)
            finishes.frame(height: Size.colours).padding(.top, size.underShapes)
            if size.hasSwitch {
                Line().padding(.top, size.overLine)
                wallpaper.frame(height: size.row).padding(.bottom, size.overLine)
            } else { Color.clear.frame(height: size.bottom) }
        }
        .font(.system(size: Theme.isHuge ? Theme.bar + 2 : Theme.body))
        .padding(.horizontal, isNarrow ? 14 : 22).padding(.top, size.top).frame(maxWidth: 720)
        .background(Theme.panel, in: .rect(cornerRadius: isNarrow ? 26 : 22)).shadow(color: Theme.shadow, radius: 45, y: 20)
        .padding(.horizontal, isNarrow ? 12 : 24)
        .accessibilityElement(children: .contain).accessibilityLabel("Change look, \(device.name)")
    }

    private func grid(_ size: Size) -> some View {
        ScrollViewReader { scroll in
            WholeRows(size: size) { ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Size.between), count: size.columns), spacing: Size.between) {
                    ForEach(shapes, id: \.id) { shape in
                        let look = DeviceLook(kind: device.look.kind, shape: shape.id, finish: device.look.finish), on = look == device.look
                        Button { pick(look) } label: {
                            VStack(spacing: 4) {
                                Group {
                                    if let image = DeviceArt.thumbnail(look) { LitDevice(image: image, look: look, screen: pictures.on(device.id, device.system), size: .small) }
                                }
                                .frame(height: 46.5)
                                Text(shape.name).font(.system(size: (isNarrow ? 12 : 13) + (Theme.isLarge ? Size.largerName : 0))).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(on ? Theme.text : Theme.soft)
                            }
                            .padding(.horizontal, 4).frame(maxWidth: .infinity).frame(height: size.shape).background(on ? Theme.fill : .clear, in: .rect(cornerRadius: 16)).contentShape(.rect)
                        }
                        .buttonStyle(.plain).accessibilityLabel(shape.name).accessibilityAddTraits(on ? .isSelected : []).id(shape.id)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize).scrollIndicatorsFlash(onAppear: true) }
            // The chosen one is there to see when the page opens. Whoever scrolls after that isn't disturbed.
            .onAppear { scroll.scrollTo(device.look.shape, anchor: .center) }
            .onChange(of: device.look.kind) { scroll.scrollTo(device.look.shape, anchor: .center) }
        }
    }

    private var finishes: some View {
        HStack(spacing: 14) {
            ForEach(DeviceLook.Finish.allCases) { finish in
                let on = finish == device.look.finish
                Button { pick(DeviceLook(kind: device.look.kind, shape: device.look.shape, finish: finish)) } label: {
                    Circle().fill(finish.swatch).overlay { Circle().strokeBorder(Theme.line) }.frame(width: 28, height: 28)
                        .padding(4).overlay { Circle().strokeBorder(Theme.accent, lineWidth: on ? 1.5 : 0) }
                        .contentShape(.rect.inset(by: -6))
                }
                .buttonStyle(.plain).help(finish.name).accessibilityLabel(finish.name).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }

    @ViewBuilder private var wallpaper: some View {
        let title = "Real wallpaper", on = Binding { pictures.isOn(for: device.id) } set: { pictures.set($0, for: device.id) }
        if pictures.isOn {
            HStack { Text(title); Spacer(); Switch(title, on) }.padding(.horizontal, 4).accessibilityRepresentation { Toggle(title, isOn: on) }
        } else {
            HStack { Text(title); Spacer(); Text("Off in Settings").font(.system(size: Theme.bar)) }.foregroundStyle(Theme.soft).padding(.horizontal, 4).accessibilityElement(children: .combine)
        }
    }

    /// The app guesses the kind; this is for when it guessed wrong.
    private func kinds(_ height: CGFloat) -> some View {
        ForEach(DeviceKind.allCases, id: \.self) { kind in
            let on = kind == device.look.kind
            Button { if !on { pick(DeviceLook(kind: kind, shape: DeviceLook.shapes(kind)[0].id, finish: device.look.finish)) } } label: {
                Image(systemName: kind == .desktop ? "desktopcomputer" : kind == .laptop ? "laptopcomputer" : "macpro.gen3")
                    .font(.system(size: isNarrow ? 17 : 14)).foregroundStyle(on ? Theme.text : Theme.soft).frame(width: height * 1.25, height: height)
                    .background(on ? Theme.fill : .clear, in: .rect(cornerRadius: 10)).contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityLabel(kind == .desktop ? "Screen" : kind == .laptop ? "Laptop" : "Tower").accessibilityAddTraits(on ? .isSelected : [])
        }
    }
}
