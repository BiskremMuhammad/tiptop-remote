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
}
