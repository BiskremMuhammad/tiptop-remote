import Foundation

/// Where everything stands in the panel of the shortcuts: the pictures of the displays, the tiles and the lines between their groups. The same on every platform.
/// One row if there is room, else the displays above the rest, else the tiles in rows of three.
public struct ShortcutRow: Equatable, Sendable {
    public static let inside = 16.0, betweenTiles = 4.0, betweenPictures = 12.0, line = 1.0
    /// Free on each side of a name. Only where all tiles are equally wide a longer name may take it.
    public static let besideName = 8.0
    static let heights = [92.0, 72, 56], tile = 104.0

    /// All within `size`, from the left. `switches`: the tile for the next display, which belongs to the pictures.
    public private(set) var pictures: [CGRect] = [], switches: CGRect?, tiles: [CGRect] = [], lines: [CGRect] = [], size = CGSize.zero

    /// A picture as wide as its display's own shape makes it.
    public static func width(of shape: CGSize, height: Double) -> Double {
        shape.width > 0 && shape.height > 0 ? max(48, min(2 * height, height * shape.width / shape.height)) : height
    }

    /// `shapes`: of the displays, two or more or none. `switches` and `groups`: the tiles, as large as they want to be with their name on one line.
    /// `width`: the most that the panel may take. `startsInTwo`: a phone never has all in one row.
    /// `high`: of a tile, by its place among all of them, the one for the next display first, when it is only this wide.
    public init(shapes: [CGSize], switches: CGSize?, groups: [[CGSize]], width: Double, startsInTwo: Bool = false, isRightToLeft: Bool = false, high: (Int, Double) -> Double) {
        let room = max(0, width - 2 * Self.inside), groups = groups.filter { !$0.isEmpty }, all = groups.flatMap { $0 }
        let highest = max(Self.tile, ((switches.map { [$0] } ?? []) + all).map(\.height).max() ?? 0)
        let between = 2 * Self.inside + Self.line
        let rest = groups.map(Self.wide).reduce(0, +) + Double(max(0, groups.count - 1)) * between
        let above = shapes.map { Self.width(of: $0, height: Self.heights[0]) }.reduce(0, +) + Double(max(0, shapes.count - 1)) * Self.betweenPictures
        let displays = shapes.isEmpty ? 0 : above + (switches.map { Self.inside + $0.width } ?? 0)

        if !startsInTwo || shapes.isEmpty, displays + (shapes.isEmpty ? 0 : between) + rest <= room {
            var x = 0.0
            if !shapes.isEmpty {
                place(shapes, Self.heights[0], in: [Self.items(shapes, switches?.width)], switches, highest, from: 0, across: displays, at: 0)
                lines.append(CGRect(x: displays + Self.inside, y: 8, width: Self.line, height: highest - 16))
                x = displays + between
            }
            place(groups, highest, from: x, at: 0)
            size = CGSize(width: x + rest, height: highest)
        } else if rest <= room {
            let (height, rows) = Self.rows(shapes, switches?.width, room), top = Self.high(rows, shapes.count, height, highest)
            let across = max(rest, rows.map { Self.wide($0, shapes, height, switches?.width) }.max() ?? 0)
            place(shapes, height, in: rows, switches, highest, from: 0, across: across, at: 0)
            let y = top + between
            lines.append(CGRect(x: 0, y: top + Self.inside, width: across, height: Self.line))
            place(groups, highest, from: (across - rest) / 2, at: y)
            size = CGSize(width: across, height: y + highest)
        } else {
            let (height, rows) = Self.rows(shapes, nil, room), tiles = (switches.map { [$0] } ?? []) + all, widest = tiles.map(\.width).max() ?? 0, name = widest - 2 * Self.besideName
            func column(_ many: Int) -> Double { (room - Double(many - 1) * Self.betweenTiles) / Double(many) }
            // Two lines hold a little less than twice as much, because names break between words.
            let many = name <= column(3) ? 3 : name <= 1.6 * column(2) ? 2 : 1, wide = min(widest, column(many)), inRow = Double(many) * (wide + Self.betweenTiles) - Self.betweenTiles
            let across = max(inRow, rows.map { Self.wide($0, shapes, height, nil) }.max() ?? 0)
            place(shapes, height, in: rows, nil, 0, from: 0, across: across, at: 0)
            var y = shapes.isEmpty ? 0 : Self.high(rows, shapes.count, height, 0) + Self.inside, places: [CGRect] = []
            for first in stride(from: 0, to: tiles.count, by: many) {
                let row = first..<min(first + many, tiles.count), tall = max(Self.tile, row.map { high($0, wide) }.max() ?? 0)
                let left = (across - Double(row.count) * (wide + Self.betweenTiles) + Self.betweenTiles) / 2
                places += row.map { CGRect(x: left + Double($0 - first) * (wide + Self.betweenTiles), y: y, width: wide, height: tall) }
                y += tall + Self.betweenTiles
            }
            if switches != nil, !places.isEmpty { self.switches = places.removeFirst() }
            self.tiles = places
            size = CGSize(width: across, height: max(0, y - Self.betweenTiles))
        }
        if isRightToLeft { turnRound() }
        func moved(_ place: CGRect) -> CGRect { place.offsetBy(dx: Self.inside, dy: Self.inside) }
        (pictures, self.switches, self.tiles, lines) = (pictures.map(moved), self.switches.map(moved), self.tiles.map(moved), lines.map(moved))
        size = CGSize(width: size.width + 2 * Self.inside, height: size.height + 2 * Self.inside)
    }

    private static func wide(_ group: [CGSize]) -> Double { group.map(\.width).reduce(0, +) + Double(group.count - 1) * betweenTiles }

    /// Pictures and, as the last one, the tile for the next display. `row` holds their places in the list, that tile comes after the pictures.
    private static func wide(_ row: [Int], _ shapes: [CGSize], _ height: Double, _ switches: CGFloat?) -> Double {
        var x = 0.0
        for (at, item) in row.enumerated() {
            if at > 0 { x += item == shapes.count ? inside : betweenPictures }
            x += item == shapes.count ? switches ?? 0 : width(of: shapes[item], height: height)
        }
        return x
    }
    /// All on one line, as high as that goes. The smallest ones may go on below.
    private static func rows(_ shapes: [CGSize], _ switches: CGFloat?, _ room: Double) -> (height: Double, rows: [[Int]]) {
        guard !shapes.isEmpty else { return (heights[0], []) }
        let all = items(shapes, switches)
        if let height = heights.first(where: { wide(all, shapes, $0, switches) <= room }) { return (height, [all]) }
        var rows: [[Int]] = [[]]
        for item in all {
            if !rows[rows.count - 1].isEmpty, wide(rows[rows.count - 1] + [item], shapes, heights.last!, switches) > room { rows.append([]) }
            rows[rows.count - 1].append(item)
        }
        return (heights.last!, rows)
    }
    private static func items(_ shapes: [CGSize], _ switches: CGFloat?) -> [Int] { Array(0..<(shapes.count + (switches == nil ? 0 : 1))) }
    private static func high(_ row: [Int], _ count: Int, _ height: Double, _ tile: Double) -> Double { row.contains(count) ? max(height, tile) : height }
    private static func high(_ rows: [[Int]], _ count: Int, _ height: Double, _ tile: Double) -> Double {
        rows.map { high($0, count, height, tile) }.reduce(0, +) + Double(max(0, rows.count - 1)) * betweenPictures
    }

    private mutating func place(_ shapes: [CGSize], _ height: Double, in rows: [[Int]], _ switches: CGSize?, _ tile: Double, from x: Double, across: Double, at y: Double) {
        guard !shapes.isEmpty else { return }
        var y = y
        for row in rows {
            // Beside the tile the pictures stand in the middle of its height.
            let tall = Self.high(row, shapes.count, height, tile)
            var x = x + (across - Self.wide(row, shapes, height, switches?.width)) / 2
            for (at, item) in row.enumerated() {
                if item == shapes.count {
                    x += at > 0 ? Self.inside : 0
                    self.switches = CGRect(x: x, y: y, width: switches?.width ?? 0, height: tall)
                } else {
                    x += at > 0 ? Self.betweenPictures : 0
                    let wide = Self.width(of: shapes[item], height: height)
                    pictures.append(CGRect(x: x, y: y + (tall - height) / 2, width: wide, height: height))
                    x += wide
                }
            }
            y += tall + Self.betweenPictures
        }
    }
    private mutating func place(_ groups: [[CGSize]], _ height: Double, from x: Double, at y: Double) {
        var x = x
        for (at, group) in groups.enumerated() {
            if at > 0 {
                lines.append(CGRect(x: x + Self.inside, y: y + 8, width: Self.line, height: height - 16))
                x += 2 * Self.inside + Self.line
            }
            for tile in group {
                tiles.append(CGRect(x: x, y: y, width: tile.width, height: height))
                x += tile.width + Self.betweenTiles
            }
            x -= Self.betweenTiles
        }
    }

    /// The groups and their tiles begin on the right. The pictures of a line keep their order.
    private mutating func turnRound() {
        func turned(_ place: CGRect) -> CGRect { CGRect(x: size.width - place.maxX, y: place.minY, width: place.width, height: place.height) }
        let old = pictures
        pictures = old.map { place in
            let row = old.filter { $0.minY == place.minY }, left = row.map(\.minX).min()!, right = row.map(\.maxX).max()!
            return place.offsetBy(dx: size.width - right - left, dy: 0)
        }
        (switches, tiles, lines) = (switches.map(turned), tiles.map(turned), lines.map(turned))
    }
}
