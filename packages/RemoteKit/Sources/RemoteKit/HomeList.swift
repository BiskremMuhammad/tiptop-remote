import CoreGraphics

/// Where everything is on the home screen when it shows the computers as a list. The designer's numbers; Android and Windows use the same.
/// With few computers the rows are larger, as long as all of them fit.
public struct HomeList: Equatable, Sendable {
    public enum Kind: Sendable { case phone, mac }

    /// 0 for the smallest rows, 1 for the largest. Every measure with a range follows it.
    public let q: CGFloat
    /// The height of a row, and how wide the place for its picture is.
    public let row: CGFloat, slot: CGFloat
    /// How large the device itself may be there, without the air around it in its picture.
    public let device: CGSize
    /// Of the whole list, and how far it is from the left edge of the screen.
    public let wide: CGFloat, left: CGFloat
    /// From the left edge of a row to the place for the picture, and from there to the words.
    public let inset: CGFloat, gap: CGFloat
    /// Text sizes.
    public let name: CGFloat, state: CGFloat
    /// How high the fade at the bottom is, when there is more than fits.
    public let fade: CGFloat
    /// Where the first row is before anybody scrolls, and what stays free below the last one. Scrolled to the end, that one stands clear of the fade.
    public let first: CGFloat, below: CGFloat
    /// What always stays free at the bottom of the screen.
    public let least: CGFloat
    public let scrolls: Bool
    public let count: Int

    /// `top`: where the first row may begin. `safe`: what the system keeps for itself at the bottom.
    /// `extra`: how much higher the rows are together because of a long message in one of them, or of large text.
    /// `text`: the sizes of the name and the state when the person wants them larger or smaller. `hasPictures`: whether the words leave room for them.
    public init(_ kind: Kind, in size: CGSize, top: CGFloat, safe: CGFloat, count: Int, extra: CGFloat = 0, text: (name: CGFloat, state: CGFloat)? = nil, hasPictures: Bool = true) {
        let isMac = kind == .mac, least = max(16, safe), smallest: CGFloat = isMac ? 84 : 96, largest: CGFloat = isMac ? 104 : 116
        let room = max(0, size.height - least - top)
        let q = min(1, max(0, (room / CGFloat(max(1, count)) - smallest) / (largest - smallest)))
        func between(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * q }
        self.q = q; self.count = count; self.least = least
        row = between(smallest, largest)
        slot = !hasPictures ? 0 : isMac ? between(104, 128) : between(104, 124)
        device = isMac ? CGSize(width: between(88, 112), height: between(60, 76)) : CGSize(width: between(92, 112), height: between(66, 82))
        wide = max(0, isMac ? min(560, size.width - 48) : min(640, size.width - 24))
        left = (size.width - wide) / 2
        (inset, gap) = isMac ? (12, 16) : (8, hasPictures ? 12 : 8)
        (name, state) = text ?? (isMac ? (15, 13) : (17, 15))
        let free = room - CGFloat(count) * row - extra
        scrolls = free < 0
        // High enough that a row which ends exactly at the edge still shows that there is more.
        fade = max(48, safe + 14)
        below = free < 0 ? fade : least
        first = top + max(0, free) * 0.44
    }

    /// The middle of the device in a row, before anybody scrolls. `above`: how much higher the rows above it are because of a message or large text.
    public func middle(_ index: Int, above: CGFloat = 0) -> CGPoint {
        CGPoint(x: left + inset + slot / 2, y: first + CGFloat(index) * row + above + row / 2 - 1)
    }
}
