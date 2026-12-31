import CoreGraphics
import Testing
@testable import RemoteKit

struct TopEdgeTests {
    @Test func staysInsideTheCorners() {
        #expect(TopEdge.middle(0, size: 36, width: 390) == 30 && TopEdge.middle(1, size: 36, width: 390) == 360 && TopEdge.middle(0.5, size: 36, width: 390) == 195)
        #expect(TopEdge.middle(0, size: 36, width: 844, left: 62, right: 62) == 80, "Beside the camera of a phone on its side")
        #expect(TopEdge.middle(-3, size: 36, width: 390) == 30 && TopEdge.middle(9, size: 36, width: 390) == 360)
        #expect(TopEdge.middle(0, size: 36, width: 40) == 20, "No room at all")
    }

    @Test func keepsItsPlace() {
        for place in [0, 0.2, 0.5, 0.93, 1] {
            let middle = TopEdge.middle(place, size: 32, width: 1100, left: 20)
            #expect(abs(TopEdge.place(middle, size: 32, width: 1100, left: 20) - place) < 1e-9)
        }
        #expect(TopEdge.place(-50, size: 32, width: 1100) == 0 && TopEdge.place(5000, size: 32, width: 1100) == 1 && TopEdge.place(20, size: 36, width: 40) == 0.5)
    }

    @Test func goesInStepsWithoutDragging() {
        #expect(TopEdge.further(left: true, than: 1) == 0.5 && TopEdge.further(left: true, than: 0.5) == 0 && TopEdge.further(left: true, than: 0) == nil)
        #expect(TopEdge.further(left: false, than: 0.2) == 0.5 && TopEdge.further(left: false, than: 0.8) == 1 && TopEdge.further(left: false, than: 1) == nil)
    }

    @Test func aDragIsNoPress() {
        var press = PressOrDrag(still: TopEdge.stillToTouch)
        #expect(press.moved(5, 5) == nil)
        #expect(!press.isDrag)
        #expect(press.moved(8, 0) == 8)
        #expect(press.moved(0, 0) == 0, "Back where it began")
        #expect(press.isDrag)
        var down = PressOrDrag(still: TopEdge.stillWithMouse)
        #expect(down.moved(0, 40) == 0, "Away from the edge it opens nothing either")
        #expect(down.isDrag)
    }

    private let window = CGRect(x: 100, y: 100, width: 1100, height: 720)
    private func shown(isFull: Bool = false) -> TopBar { var bar = TopBar(); bar.moved(to: 1, isFull: isFull, isAtTop: true, isOpen: false); return bar }

    @Test func theBarComesAndGoes() {
        var bar = TopBar()
        bar.moved(to: 6, isFull: false, isAtTop: true, isOpen: false)
        #expect(!bar.isShown)
        bar.moved(to: 5, isFull: true, isAtTop: true, isOpen: false)
        #expect(!bar.isShown, "In full screen only at the very edge")
        bar.moved(to: 5, isFull: false, isAtTop: true, isOpen: false)
        #expect(bar.isShown)
        for y in [20.0, 60, 80] { bar.moved(to: y, isFull: false, isAtTop: true, isOpen: false); #expect(bar.isShown, "It doesn't flicker on the way to it") }
        bar.moved(to: 81, isFull: false, isAtTop: true, isOpen: true)
        #expect(bar.isShown, "Not under open controls")
        bar.moved(to: 81, isFull: false, isAtTop: true, isOpen: false)
        #expect(!bar.isShown)
    }

    @Test func firstThePictureThenTheBar() {
        var bar = TopBar()
        bar.moved(to: 1, isFull: false, isAtTop: false, isOpen: false)
        #expect(!bar.isShown)
        bar.pictureIsAtTop()
        #expect(bar.isShown)
        var gone = TopBar()
        gone.moved(to: 1, isFull: false, isAtTop: false, isOpen: false)
        gone.left()
        gone.pictureIsAtTop()
        #expect(!gone.isShown, "The mouse isn't there any more")
    }

    @Test func theBarDoesNotStayWithoutTheMouse() {
        var bar = shown()
        bar.left()
        bar.look(mouse: CGPoint(x: 130, y: 805), window: window, isOpen: false)
        #expect(bar.isShown, "Over the window's own buttons")
        bar.look(mouse: CGPoint(x: 130, y: 821), window: window, isOpen: true)
        #expect(bar.isShown, "Its controls are open")
        bar.look(mouse: CGPoint(x: 130, y: 821), window: window, isOpen: false)
        #expect(!bar.isShown, "Over the top, also from the buttons, and once the controls are closed")
        for place in [CGPoint(x: 99, y: 400), CGPoint(x: 1201, y: 400), CGPoint(x: 500, y: 99)] {
            var bar = shown()
            bar.look(mouse: place, window: window, isOpen: false)
            #expect(!bar.isShown)
        }
        var full = shown(isFull: true)
        full.look(mouse: CGPoint(x: 700, y: 900), window: CGRect(x: 0, y: 0, width: 1440, height: 900), isOpen: false)
        #expect(full.isShown, "At the very top of the screen")
        for y in [0.0, 1, 20, 40, 0] { full.moved(to: y, isFull: true, isAtTop: true, isOpen: false); #expect(full.isShown, "It stays under a mouse that rests on it") }
        full.left()
        full.look(mouse: CGPoint(x: 700, y: 932), window: CGRect(x: 0, y: 0, width: 1440, height: 932), isOpen: false)
        #expect(full.isShown, "Beside the camera, above the window: the whole screen counts")
    }
}
