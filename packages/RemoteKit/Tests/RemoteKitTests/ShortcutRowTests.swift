import Foundation
import Testing
@testable import RemoteKit

@Suite struct ShortcutRowTests {
    private static let wide = CGSize(width: 2560, height: 1600), tile = CGSize(width: 88, height: 104), next = CGSize(width: 107, height: 104)
    private func row(_ displays: Int, _ width: Double, shape: CGSize = wide, groups: [Int] = [2, 2, 1], tile: CGSize = tile, next: CGSize = next, isPhone: Bool = false, isRightToLeft: Bool = false) -> ShortcutRow {
        ShortcutRow(shapes: Array(repeating: shape, count: displays), switches: displays > 0 ? next : nil, groups: groups.map { Array(repeating: tile, count: $0) }, width: width, startsInTwo: isPhone,
                    isRightToLeft: isRightToLeft) { _, _ in tile.height }
    }
    private func all(_ row: ShortcutRow) -> [CGRect] { row.pictures + (row.switches.map { [$0] } ?? []) + row.tiles }

    @Test func oneRowWhereThereIsRoom() {
        let one = row(0, 1000), two = row(2, 1100)
        #expect(one.size == CGSize(width: 546, height: 136) && one.lines.count == 2 && one.switches == nil)
        #expect(one.lines[0] == CGRect(x: 16 + 180 + 16, y: 24, width: 1, height: 88))
        #expect(abs(two.size.width - 1008.4) < 0.01 && two.size.height == 136 && two.lines.count == 3)
        #expect(two.pictures[0].minY == 22 && two.pictures[0].height == 92 && abs(two.pictures[1].minX - two.pictures[0].maxX - 12) < 1e-9)
        #expect(abs(two.switches!.minX - two.pictures[1].maxX - 16) < 1e-9 && two.tiles.allSatisfy { $0.minY == 16 && $0.height == 104 })
        #expect(row(0, 546).size.width == 546 && row(0, 545).size.height > 136)
    }

    @Test func theDisplaysAboveTheRest() {
        let small = row(2, 796)
        #expect(small.size == CGSize(width: 546, height: 273))
        #expect(small.lines[0] == CGRect(x: 16, y: 16 + 104 + 16, width: 514, height: 1) && small.tiles.allSatisfy { $0.minY == 153 })
        #expect(row(2, 2000, isPhone: true).size == small.size, "A phone always begins here")
        #expect(row(0, 2000, isPhone: true).size.height == 136, "With one display there is only the lower row")
        // The smallest window: four at 16 : 10, four at 16 : 9, and nine.
        #expect(row(4, 796).pictures.allSatisfy { $0.height == 92 })
        #expect(row(4, 796, shape: CGSize(width: 1920, height: 1080)).pictures.allSatisfy { $0.height == 72 })
        let nine = row(9, 796)
        #expect(nine.pictures.allSatisfy { $0.height == 56 } && Set(nine.pictures.map(\.minY)).count == 2 && nine.size.width <= 796)
    }

    @Test func rowsOfThree() {
        let phone = row(2, 369, isPhone: true)
        #expect(phone.lines.isEmpty && phone.size.height == 352 && phone.size.width == 361)
        #expect(phone.switches!.minY == 16 + 92 + 16 && phone.tiles[0].minY == phone.switches!.minY && phone.tiles[2].minY == phone.switches!.maxY + 4)
        #expect(all(phone).dropFirst(2).allSatisfy { $0.width == 107 })
        // The longest name still fits on one line, only with less beside it.
        let long = CGSize(width: 117, height: 104)
        let fits = row(2, 369, next: long, isPhone: true), two = row(2, 340, next: long, isPhone: true)
        #expect(abs(fits.size.width - 369) < 1e-9 && fits.size.height == 352 && two.tiles[1].minY > two.tiles[0].minY, "Else rows of two")
        // Five tiles: the last two in the middle.
        let one = row(0, 369, isPhone: true)
        #expect(one.tiles.count == 5 && abs(one.tiles[3].minX + one.tiles[4].maxX - one.size.width) < 1e-9)
        // Large text: two, then one beside each other.
        let large = CGSize(width: 200, height: 150), huge = CGSize(width: 330, height: 200)
        #expect(Set(row(2, 369, tile: large, next: large, isPhone: true).tiles.map(\.width)) == [166.5])
        #expect(Set(row(2, 369, tile: huge, next: huge, isPhone: true).tiles.map(\.minX)).count == 1)
    }

    /// Whatever there is and however little room: nothing lies over anything else, all is inside, and in the middle.
    @Test func everythingHasItsPlace() {
        for displays in [0, 2, 3, 4, 9, 16] { for shape in [Self.wide, CGSize(width: 1080, height: 1920), CGSize(width: 9000, height: 400), CGSize(width: 1, height: 9000)] {
            for width in stride(from: 296.0, through: 2000, by: 71) { for isPhone in [false, true] { for turned in [false, true] {
                let row = row(displays, width, shape: shape, isPhone: isPhone, isRightToLeft: turned), all = all(row)
                let inside = CGRect(origin: .zero, size: row.size).insetBy(dx: 15.99, dy: 15.99)
                #expect(row.pictures.count == displays && row.tiles.count == 5 && row.size.width <= width + 0.01)
                #expect(all.allSatisfy(inside.contains), "\(displays) \(width)")
                for (at, one) in all.enumerated() { for two in all[(at + 1)...] { #expect(!one.insetBy(dx: 0.01, dy: 0.01).intersects(two)) } }
                #expect(row.pictures.allSatisfy { $0.width >= 48 && $0.width <= 2 * $0.height })
            } } }
        } }
    }

    @Test func fromRightToLeft() {
        let row = row(2, 1100, isRightToLeft: true)
        #expect(row.tiles.last!.minX == 16 && row.switches!.maxX < row.pictures[0].minX, "Leave is at the left end")
        #expect(row.pictures[0].maxX < row.pictures[1].minX && abs(row.pictures[1].maxX - (row.size.width - 16)) < 1e-9, "The pictures keep their order")
    }

    @Test func widthOfAPicture() {
        #expect(ShortcutRow.width(of: Self.wide, height: 92) == 147.2 && ShortcutRow.width(of: CGSize(width: 9000, height: 400), height: 92) == 184)
        #expect(ShortcutRow.width(of: CGSize(width: 1080, height: 1920), height: 56) == 48 && ShortcutRow.width(of: .zero, height: 92) == 92)
    }
}
