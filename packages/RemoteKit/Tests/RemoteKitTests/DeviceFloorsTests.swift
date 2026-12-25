import CoreGraphics
import Foundation
@testable import RemoteKit
import Testing

struct DeviceFloorsTests {
    @Test func whatCannotBeReadIsLeftOut() {
        let floors = DeviceFloors(Data(#"{"laptop-a":[0.8,0.6],"laptop-b":[0.8],"laptop-c":[0.8,0],"laptop-d":[0.8,1.1],"laptop-e":"0.8"}"#.utf8), steps: 2)
        #expect(floors.edges == ["laptop-a": [0.8, 0.6]])
        #expect(floors.edge("laptop-a", step: 1) == 0.6)
        #expect(floors.edge("laptop-a", step: 2) == nil && floors.edge("laptop-b", step: 0) == nil)
        #expect(DeviceFloors(Data(), steps: 2).edges.isEmpty)
    }

    @Test func theShadowLiesUnderTheLowerEdge() {
        #expect(abs(DeviceFloors.shadow(under: 0.588) - 0.608) < 1e-9)
        #expect(DeviceFloors.shadow(under: nil) == 0.895)
    }

    @Test func facingYouAllStandOnOneLine() {
        for edge in [0.588, 0.694, 0.969] as [CGFloat] {
            #expect(DeviceFloors.shift(edge, turned: 0) == 0)
            #expect(abs(edge + DeviceFloors.shift(edge, turned: 1) - 0.88) < 1e-9)
        }
        #expect(abs(DeviceFloors.shift(0.68, turned: 0.5) - 0.1) < 1e-9)
        #expect(DeviceFloors.shift(nil, turned: 1) == 0)
    }

    @Test func everyShapeThatShipsHasItsFloor() throws {
        let folder = URL(filePath: #filePath).appending(path: "../../../../../apps/mac/Resources/Devices").standardized
        let floors = DeviceFloors(try Data(contentsOf: folder.appending(path: "floor.json")), steps: 16)
        let shapes = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix("-00.webp") }.map { $0.split(separator: "-").prefix(2).joined(separator: "-") })
        #expect(shapes.count >= 15 && Set(floors.edges.keys) == shapes)
    }
}
