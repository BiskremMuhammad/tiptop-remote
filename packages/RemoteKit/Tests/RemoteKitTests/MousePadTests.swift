import CoreGraphics
import Testing
@testable import RemoteKit

struct MousePadTests {
    private typealias Point = MousePad.Point
    private let here = MousePad.Point(100, 100)

    /// One finger down, and up again after a while.
    private func tap(_ pad: inout MousePad, at time: Double, for length: Double = 0.1) -> [MousePad.Act] {
        pad.began([here], at: time) + pad.ended(first: true, left: 0, at: time + length)
    }
    /// Where the pointer is after all of that.
    private func way(_ acts: [MousePad.Act]) -> Point {
        acts.reduce(into: Point(0, 0)) { if case .move(let x, let y) = $1 { $0.x += x; $0.y += y } }
    }

    @Test func fasterFingersGoFurther() {
        #expect(MousePad.gain(0) == 1.5 && MousePad.gain(300) == 1.5 && MousePad.gain(900) == 2.25 && MousePad.gain(1500) == 3 && MousePad.gain(9000) == 3)
        #expect(MousePad.gain(.infinity) == 1.5 && MousePad.gain(.nan) == 1.5)
        var pad = MousePad(), slow: [MousePad.Act] = pad.began([here], at: 0)
        for step in 1...50 { slow += pad.moved([Point(100 + Double(step), 100)], at: Double(step) * 0.02) }
        slow += pad.ended(first: true, left: 0, at: 2)
        #expect(way(slow) == Point(75, 0), "50 points at 50 a second, and no click")
        #expect(slow.count == 50)
    }

    @Test func tapsClick() {
        var pad = MousePad()
        #expect(tap(&pad, at: 0) == [.click(count: 1)])
        #expect(tap(&pad, at: 0.3) == [.click(count: 2)])
        #expect(tap(&pad, at: 0.6) == [.click(count: 3)])
        #expect(tap(&pad, at: 1.2) == [.click(count: 1)], "Too late for a double click")
        #expect(tap(&pad, at: 3, for: 0.6) == [], "Held, and nobody asked in time")
        // A thumb rolls a little. The click is where the pointer was.
        var acts = pad.began([here], at: 5) + pad.moved([Point(105, 103)], at: 5.05)
        acts += pad.ended(first: true, left: 0, at: 5.1)
        #expect(acts.count == 3 && acts.suffix(2) == [.back, .click(count: 1)])
        // Slid in between: it is another place.
        _ = pad.began([here], at: 5.2); _ = pad.moved([Point(140, 100)], at: 5.25); _ = pad.ended(first: true, left: 0, at: 5.3)
        #expect(tap(&pad, at: 5.4) == [.click(count: 1)])
        _ = pad.began([here], at: 9)
        #expect(pad.ended(first: true, left: 0, at: 9.1, isCancelled: true) == [])
    }

    @Test func holdingDrags() {
        var pad = MousePad()
        _ = pad.began([here], at: 0)
        #expect(pad.mayHold)
        #expect(pad.held() == [.hold])
        #expect(pad.isDragging && pad.isPointing)
        #expect(pad.moved([Point(110, 100)], at: 1) == [.move(15, 0)])
        #expect(pad.began([Point(110, 100), Point(200, 100)], at: 1.1) == [], "Another finger changes nothing")
        #expect(pad.ended(first: false, left: 1, at: 1.2) == [])
        #expect(pad.ended(first: true, left: 0, at: 1.3) == [.letGo])
        // Taken away by the system.
        _ = pad.began([here], at: 5); _ = pad.held()
        #expect(pad.ended(first: true, left: 0, at: 6, isCancelled: true) == [.letGo])
        // Already on its way.
        _ = pad.began([here], at: 8); _ = pad.moved([Point(108, 100)], at: 8.3)
        #expect(pad.held() == [])
    }

    @Test func twoFingers() {
        var pad = MousePad()
        let two = [here, Point(160, 100)]
        func down(_ time: Double) -> [MousePad.Act] { pad.began([here], at: time) + pad.began(two, at: time + 0.05) }
        #expect(down(0) == [])
        #expect(pad.ended(first: false, left: 1, at: 0.2) == [.rightClick])
        #expect(pad.ended(first: true, left: 0, at: 0.25) == [], "Only once, and no click after it")
        _ = down(1)
        #expect(pad.held() == [])
        #expect(pad.ended(first: true, left: 0, at: 2) == [], "Rested there")
        _ = down(3)
        #expect(pad.moved([Point(100, 110), Point(160, 110)], at: 3.1) == [.startScroll])
        #expect(pad.moved([Point(100, 115), Point(160, 115)], at: 3.2) == [.scroll(0, 5)])
        #expect(pad.ended(first: false, left: 1, at: 3.3) == [.endScroll])
        #expect(pad.moved([Point(180, 180)], at: 3.4) == [], "The other finger doesn't move the pointer")
        #expect(pad.began([Point(180, 180), here], at: 3.5) == [])
        #expect(pad.ended(first: true, left: 0, at: 3.6) == [], "Scrolling on is no right click")
        _ = down(5)
        #expect(pad.moved([Point(80, 100), Point(180, 100)], at: 5.1) == [])
        #expect(pad.moved([Point(30, 100), Point(230, 100)], at: 5.2) == [.pinch(2, around: Point(130, 100), 0, 0)])
        #expect(pad.ended(first: true, left: 0, at: 5.3) == [])
        _ = down(7)
        #expect(pad.began(two + [here], at: 7.1) == [])
        #expect(pad.ended(first: true, left: 0, at: 7.2) == [], "Three fingers are nothing")
        // The finger that closed the controls stays down, and another one comes.
        pad.forget()
        #expect(pad.began(two, at: 9) == [])
        #expect(pad.moved([Point(100, 150), Point(160, 150)], at: 9.1) == [])
        #expect(pad.ended(first: true, left: 1, at: 9.2) == [])
        #expect(pad.began(two, at: 9.3) == [])
        #expect(pad.ended(first: true, left: 0, at: 9.4) == [])
        #expect(tap(&pad, at: 10) == [.click(count: 1)])
    }

    /// Whatever fingers do in whatever order: once all are up, or something came over the picture, nothing is held over there.
    @Test func nothingStaysPressed() {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<3000 {
            var pad = MousePad(), fingers: [Point] = [], time = 0.0, isDown = false
            func check(_ acts: [MousePad.Act]) {
                for act in acts {
                    switch act {
                    case .hold: #expect(!isDown); isDown = true
                    case .letGo: #expect(isDown); isDown = false
                    case .click, .rightClick: #expect(!isDown)
                    default: break
                    }
                }
                #expect(isDown == pad.isDragging)
            }
            for _ in 0..<40 {
                time += .random(in: 0.005...0.5, using: &random)
                switch Int.random(in: 0..<12, using: &random) {
                case 0...3: fingers.append(Point(.random(in: 0...400, using: &random), 100)); check(pad.began(fingers, at: time))
                case 4...6 where !fingers.isEmpty: fingers[0].x += .random(in: -20...20, using: &random); check(pad.moved(fingers, at: time))
                case 7: check(pad.held())
                case 8: pad.forget(); isDown = false; check([]); if fingers.isEmpty { pad = MousePad() }
                default:
                    guard let one = fingers.indices.randomElement(using: &random) else { continue }
                    fingers.remove(at: one)
                    check(pad.ended(first: one == 0, left: fingers.count, at: time, isCancelled: Bool.random(using: &random)))
                }
                if fingers.isEmpty { #expect(!isDown) }
            }
        }
    }

    @Test func theArrowStaysVisible() {
        func along(_ start: Double, _ end: Double, _ arrow: Double = PointerReach.right) -> [Double] {
            let reach = PointerReach.along(room: (0, 400), picture: (start, end), arrow: arrow)
            return [reach.start, reach.end]
        }
        #expect(along(-300, 900) == [0, 384] && along(-300, 900, PointerReach.bottom) == [0, 376], "More picture there")
        #expect(along(-800, 400) == [0, 400] && along(-800, 400.4) == [0, 400], "Its end")
        #expect(along(0, 400) == [0, 400] && along(100, 300) == [100, 300], "All of it")
        #expect(along(-300, 5) == [0, 5] && PointerReach.along(room: (0, 10), picture: (-50, 90), arrow: 16) == (0, 0), "Hardly any room")
    }

    /// What a view does with all of that, on a room of 800 x 500 with a picture of the same shape.
    private struct Glass {
        var pad = MousePad(), view = Viewport(), pointer = GlassPointer(), time = 0.0
        /// Where on the other screen it was clicked or taken hold of.
        var pressed: [CGPoint] = []
        init(zoom: Double, at tip: CGPoint) {
            view.setPicture(CGSize(width: 1600, height: 1000))
            view.setRoom(full: CGRect(x: 0, y: 0, width: 800, height: 500), free: CGRect(x: 0, y: 0, width: 800, height: 500), focus: CGPoint(x: 0.5, y: 0.5))
            view.zoom(by: zoom, around: CGPoint(x: 400, y: 250))
            pointer.put(tip, in: view)
        }
        mutating func act(_ acts: [MousePad.Act]) {
            for act in acts {
                switch act {
                case .move(let x, let y): pointer.move(x, y, in: view)
                case .back: pointer.back(in: view)
                case .click, .rightClick, .hold: pressed.append(pointer.place)
                default: break
                }
            }
        }
        /// Down, and rolling this far in as many steps, 60 a second, with the picture pushed in between.
        mutating func finger(_ x: Double, _ y: Double, steps: Int) {
            pointer.began()
            act(pad.began([.init(100, 100)], at: time))
            for step in 1...steps {
                time += 1 / 60
                act(pad.moved([.init(100 + x * Double(step) / Double(steps), 100 + y * Double(step) / Double(steps))], at: time))
                if pad.isPointing { _ = pointer.push(&view, for: 1 / 60) }
            }
        }
    }

    @Test func aTapClicksWhereThePointerWas() {
        for zoom in [1.0, 2, 5] {
            for tip in [CGPoint(x: 400, y: 250), CGPoint(x: 800, y: 500), CGPoint(x: 0, y: 0), CGPoint(x: 764, y: 456), CGPoint(x: 20, y: 480), CGPoint(x: 799, y: 3)] {
                for (x, y) in [(4.5, 0.0), (-4.5, 0), (3, 3), (0, -4.5)] {
                    var glass = Glass(zoom: zoom, at: tip)
                    let was = glass.pointer.place, frame = glass.view.frame
                    glass.finger(x, y, steps: 6)
                    glass.act(glass.pad.ended(first: true, left: 0, at: glass.time))
                    #expect(glass.pressed == [was] && glass.view.frame == frame, "A tap at \(tip), \(zoom) x")
                    var held = Glass(zoom: zoom, at: tip)
                    held.finger(x, y, steps: 24)
                    held.act(held.pad.held())
                    #expect(held.pressed == [was] && held.view.frame == frame, "Held at \(tip), \(zoom) x")
                    var two = Glass(zoom: zoom, at: tip)
                    two.finger(x, y, steps: 3)
                    two.act(two.pad.began([.init(100 + x, 100 + y), .init(150, 100)], at: two.time))
                    two.act(two.pad.ended(first: true, left: 0, at: two.time + 0.1))
                    #expect(two.pressed == [was], "With two at \(tip), \(zoom) x")
                }
            }
        }
    }

    /// Sliding to an edge and staying there brings the picture's end. Then the tip gets to its very last point, and what was under it goes along.
    @Test func slidingToAnEdgeGoesOnToTheEnd() {
        var glass = Glass(zoom: 3, at: CGPoint(x: 400, y: 250))
        glass.finger(300, 200, steps: 30)
        #expect(glass.pointer.tip(in: glass.view).x <= 784.01 || glass.view.frame.maxX < 800.5)
        for _ in 0..<600 { _ = glass.pointer.push(&glass.view, for: 1 / 60) }
        #expect(abs(glass.view.frame.maxX - 800) < 0.01 && abs(glass.view.frame.maxY - 500) < 0.01)
        glass.finger(200, 200, steps: 20)
        #expect(glass.pointer.place == CGPoint(x: 1, y: 1))
    }

    /// The pointer goes as far as it can, and the picture comes until its last point is under the tip. Equally fast on all sides.
    @Test func everyPlaceCanBeReached() {
        for arrow in [PointerReach.right, PointerReach.bottom] {
            var picture = (start: 0.0, end: 1200.0), fastest = 0.0
            for _ in 0..<1000 {
                let reach = PointerReach.along(room: (0, 400), picture: picture, arrow: arrow)
                let speed = EdgePush.speed(at: reach.end - reach.start, length: reach.end - reach.start), way = min(speed / 60, picture.end - 400)
                fastest = max(fastest, speed)
                picture = (picture.start - way, picture.end - way)
            }
            #expect(picture == (-800, 400) && fastest == EdgePush.fastest)
            #expect(PointerReach.along(room: (0, 400), picture: picture, arrow: arrow).end == 400)
            #expect(EdgePush.speed(at: 0, length: 400 - arrow) == -EdgePush.fastest)
        }
    }
}
