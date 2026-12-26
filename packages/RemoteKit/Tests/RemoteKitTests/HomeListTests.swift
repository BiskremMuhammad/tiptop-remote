import CoreGraphics
import Testing
@testable import RemoteKit

/// The numbers are those of the designer's drawing.
struct HomeListTests {
    private func phone(_ count: Int, extra: CGFloat = 0) -> HomeList { HomeList(.phone, in: CGSize(width: 393, height: 852), top: 111, safe: 34, count: count, extra: extra) }
    private func small(_ count: Int) -> HomeList { HomeList(.phone, in: CGSize(width: 375, height: 667), top: 72, safe: 0, count: count) }
    private func mac(_ count: Int) -> HomeList { HomeList(.mac, in: CGSize(width: 1100, height: 760), top: 48, safe: 0, count: count) }
    private func same(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.01 }

    @Test func fewComputersHaveLargeRows() {
        let list = phone(3)
        #expect(list.q == 1 && list.row == 116 && list.slot == 124 && list.device == CGSize(width: 112, height: 82))
        #expect(list.wide == 369 && list.left == 12 && !list.scrolls)
        #expect(same(list.first, 268.96), "44% of what is free is above")
        #expect(list.middle(0).x == 82 && same(list.middle(2).y, 268.96 + 232 + 57))
        #expect(mac(3).row == 104 && mac(3).slot == 128 && mac(3).device == CGSize(width: 112, height: 76) && mac(3).wide == 560 && mac(3).left == 270)
        #expect(small(3).row == 116)
    }

    @Test func manyComputersHaveSmallRowsAndScroll() {
        let list = phone(8)
        #expect(list.q == 0 && list.row == 96 && list.slot == 104 && list.device == CGSize(width: 92, height: 66))
        #expect(list.scrolls && list.first == 111)
        #expect(small(8).scrolls && small(8).first == 72)
        #expect(list.fade == 48 && list.below == 48 && small(8).fade == 48 && small(8).below == 48, "The last row stands clear of the fade")
        // The smallest window: seven rows end almost at its edge, and only the fade says that there is an eighth.
        let window = HomeList(.mac, in: CGSize(width: 820, height: 632), top: 48, safe: 0, count: 8)
        #expect(window.scrolls && window.fade == 48 && window.below == 48 && abs(window.first + 7 * window.row - 632) < 5)
        #expect(phone(3).below == 34 && small(3).below == 16)
    }

    /// In between, everything follows the same number, and all rows fit exactly.
    @Test func inBetweenTheyFillTheRoom() {
        let list = phone(7), eight = mac(8)
        #expect(list.q > 0 && list.q < 1 && !list.scrolls)
        #expect(same(list.row * 7, 852 - 34 - 111) && same(list.first, 111))
        #expect(same(list.slot, 104 + 20 * list.q) && same(list.device.width, 92 + 20 * list.q) && same(list.device.height, 66 + 16 * list.q))
        #expect(eight.row == 87 && same(eight.q, 0.15) && !eight.scrolls)
    }

    /// A long message makes its row higher. The others make room, and nothing gets smaller.
    @Test func aMessageMovesTheOthers() {
        let list = phone(3, extra: 32)
        #expect(list.row == 116 && same(list.first, phone(3).first - 32 * 0.44))
        #expect(same(list.middle(2, above: 32).y - list.middle(1).y, 116 + 32))
        #expect(phone(7, extra: 32).scrolls && phone(7, extra: 32).first == 111)
    }

    /// Larger words make rows higher and never smaller. When they need the picture's room, they begin where it did.
    @Test func largeTextMovesTheOthersToo() {
        func list(_ extra: CGFloat, hasPictures: Bool) -> HomeList { HomeList(.phone, in: CGSize(width: 393, height: 852), top: 111, safe: 34, count: 3, extra: extra, text: (53, 49), hasPictures: hasPictures) }
        #expect(list(0, hasPictures: true).name == 53 && list(0, hasPictures: true).state == 49 && phone(3).name == 17 && phone(3).state == 15)
        #expect(list(30, hasPictures: true).row == phone(3).row && list(30, hasPictures: true).slot == phone(3).slot)
        #expect(list(0, hasPictures: false).slot == 0 && list(400, hasPictures: false).scrolls)
    }

    @Test func aWideScreenAndATinyWindow() {
        let pad = HomeList(.phone, in: CGSize(width: 1032, height: 1376), top: 76, safe: 20, count: 4), tiny = HomeList(.mac, in: CGSize(width: 40, height: 30), top: 48, safe: 0, count: 3)
        #expect(pad.wide == 640 && pad.left == 196)
        #expect(tiny.wide == 0 && tiny.scrolls && tiny.first == 48 && tiny.row == 84)
        #expect(HomeList(.phone, in: .zero, top: 0, safe: 0, count: 0).row.isFinite)
    }
}
