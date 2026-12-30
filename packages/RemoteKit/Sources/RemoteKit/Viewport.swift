import AVFoundation

/// Where the other computer's picture is on this screen: fitted to the room there is, then zoomed and moved by the person.
public struct Viewport: Sendable {
    public init() {}
    public static let furthest: CGFloat = 5
    public private(set) var picture = CGSize(width: 16, height: 10)
    /// All the room there is, and the part of it the on-screen keyboard leaves free. The picture doesn't shrink for the keyboard; it moves.
    public private(set) var full = CGRect.zero, free = CGRect.zero
    public private(set) var zoom: CGFloat = 1
    private var origin = CGPoint.zero

    public var frame: CGRect {
        let fit = full.isEmpty ? .zero : AVMakeRect(aspectRatio: picture, insideRect: full).size, size = CGSize(width: fit.width * zoom, height: fit.height * zoom)
        // Centred while it fits, else without a gap at either edge.
        func place(_ at: CGFloat, _ length: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            length <= high - low ? (low + high - length) / 2 : min(low, max(high - length, at))
        }
        return CGRect(origin: CGPoint(x: place(origin.x, size.width, free.minX, free.maxX), y: place(origin.y, size.height, free.minY, free.maxY)), size: size)
    }

    public mutating func setPicture(_ size: CGSize) { if size.width > 0, size.height > 0 { picture = size } }

    /// `focus` is where the person is working. It stays in sight.
    public mutating func setRoom(full: CGRect, free: CGRect, focus: CGPoint) {
        self.full = full; self.free = free
        let size = frame.size
        origin = CGPoint(x: free.midX - focus.x * size.width, y: free.midY - focus.y * size.height)
        origin = frame.origin
    }

    public mutating func zoom(by factor: CGFloat, around point: CGPoint) {
        guard factor.isFinite, factor > 0 else { return }
        let old = frame, next = min(Self.furthest, max(1, zoom * factor)), change = next / zoom
        zoom = next
        origin = CGPoint(x: point.x - (point.x - old.minX) * change, y: point.y - (point.y - old.minY) * change)
        origin = frame.origin
    }

    public mutating func move(by delta: CGVector) {
        let now = frame.origin
        origin = CGPoint(x: now.x + delta.dx, y: now.y + delta.dy)
        origin = frame.origin
    }

    public var isAtTop: Bool { frame.minY >= free.minY - 0.5 }

    /// What of the picture one can see.
    public var seen: CGRect { free.isEmpty ? .zero : frame.intersection(free) }
    /// Where a pointer that a finger moves can be, with all of its arrow in sight.
    public var reach: CGRect {
        let frame = frame
        let x = PointerReach.along(room: (free.minX, free.maxX), picture: (frame.minX, frame.maxX), arrow: PointerReach.right)
        let y = PointerReach.along(room: (free.minY, free.maxY), picture: (frame.minY, frame.maxY), arrow: PointerReach.bottom)
        return CGRect(x: x.start, y: y.start, width: x.end - x.start, height: y.end - y.start)
    }
    /// The place there that is closest to this one.
    public func nearest(_ point: CGPoint) -> CGPoint { CGPoint(x: max(reach.minX, min(reach.maxX, point.x)), y: max(reach.minY, min(reach.maxY, point.y))) }
    /// A place on the other screen, from 0 to 1, on this one.
    public func place(_ fraction: CGPoint) -> CGPoint { CGPoint(x: frame.minX + fraction.x * frame.width, y: frame.minY + fraction.y * frame.height) }

    /// A place on this screen as a place on the other one, from 0 to 1.
    public func fraction(_ point: CGPoint) -> CGPoint {
        let frame = frame
        func part(_ value: CGFloat, _ start: CGFloat, _ length: CGFloat) -> CGFloat { length > 0 ? max(0, min(1, (value - start) / length)) : 0 }
        return CGPoint(x: part(point.x, frame.minX, frame.width), y: part(point.y, frame.minY, frame.height))
    }
}
