import Foundation
import Testing
@testable import FloorPlanKit

/// 4 × 3 m-es szoba; az 1. fal a jobb oldali.
private func box() -> Room { Room(name: "R", corners: [Vec2(0, 0), Vec2(4, 0), Vec2(4, 3), Vec2(0, 3)], height: 2.6) }

private func near(_ a: Vec2, _ b: Vec2) -> Bool { length(a - b) < 0.001 }

@Suite struct ContourMacTests {
    @Test func wallLength() {
        var r = box()
        do { let ok = r.setWallLength(0, to: 4.25); #expect(ok) }
        #expect(abs(r.wallLength(0) - 4.25) < 0.001 && abs(r.wallLength(2) - 4.25) < 0.001)
        #expect(near(r.corners[0], Vec2(0, 0)), "az eleje marad")
        #expect(r.original != nil)
        do { let ok = r.setWallLength(0, to: 4, movingStart: true); #expect(ok) }
        #expect(near(r.corners[0], Vec2(0.25, 0)) && near(r.corners[1], Vec2(4.25, 0)), "a vége marad")
        do { let ok = r.setWallLength(0, to: 0); #expect(!ok) }
    }

    @Test func wallLengthWithSlantedNeighbour() {
        var r = Room(name: "R", corners: [Vec2(0, 0), Vec2(4, 0), Vec2(5, 3), Vec2(0, 3)], height: 2.6)
        do { let ok = r.setWallLength(0, to: 4.5); #expect(ok) }
        #expect(abs(r.wallLength(0) - 4.5) < 0.001)
        #expect(near(r.corners[2], Vec2(5.5, 3)), "a ferde fal párhuzamosan tolódik")
    }

    @Test func problems() {
        #expect(Room.outlineProblem(box().corners) == nil)
        #expect(Room.outlineProblem([Vec2(0, 0), Vec2(4, 0), Vec2(0, 3), Vec2(4, 3)]) == "a falak metszenék egymást")
        #expect(Room.outlineProblem([Vec2(0, 0), Vec2(4, 0), Vec2(4.005, 0), Vec2(0, 3)]) == "egy fal 1 cm-nél rövidebb lenne")
        #expect(Room.outlineProblem([Vec2(0, 0), Vec2(4, 0)]) != nil)
    }

    @Test func openings() throws {
        var r = box()
        let added = r.addOpening(.door, wall: 0, at: 0.1)
        let id = try #require(added)
        var s = try #require(r.openingSpan(id))
        #expect(abs(s.start) < 1e-9 && abs(s.end - 0.9) < 1e-9, "a falon belül marad")
        do { let ok = r.moveOpening(id, center: 9); #expect(ok) }
        s = try #require(r.openingSpan(id))
        #expect(abs(s.end - 4) < 1e-9 && abs(s.start - 3.1) < 1e-9)
        do { let ok = r.resizeOpening(id, movingStart: true, to: 2.5); #expect(ok) }
        s = try #require(r.openingSpan(id))
        #expect(abs(s.start - 2.5) < 1e-9 && abs(s.end - 4) < 1e-9)
        do { let ok = r.resizeOpening(id, movingStart: false, to: 0); #expect(ok) }
        s = try #require(r.openingSpan(id))
        #expect(abs(s.end - s.start - Room.minOpeningWidth) < 1e-9 && abs(s.start - 2.5) < 1e-9)
        #expect(r.original == nil, "nyílás nem kontúrszerkesztés")
        do { let ok = r.addOpening(.window, wall: 7, at: 1) == nil; #expect(ok) }
    }

    @Test func niche() {
        var r = box()
        do { let ok = r.addNiche(onWall: 0, start: 1, sill: 0.9, width: 0.5, height: 0.4, depth: 0.12); #expect(ok) }
        #expect(r.openings.first?.kind == .niche && abs((r.openings.first?.position ?? 0) - 1.25 / 4) < 1e-6)
        do { let ok = r.addNiche(onWall: 0, start: 8, sill: 0.9, width: 0.5, height: 0.4, depth: 0.12); #expect(!ok) }
    }

    @Test func furniture() {
        var f = Furniture(name: "Asztal", center: Vec2(1, 1), size: Vec2(1, 0.6), angle: .pi / 2, height: 0.7)
        #expect(f.contains(Vec2(1, 1.45)) && !f.contains(Vec2(1.45, 1)))
        let fixed = f.world(Vec2(-0.5, -0.3))
        f.resize(sx: 1, sy: 1, to: f.world(Vec2(0.9, 0.5)))
        #expect(near(f.size, Vec2(1.4, 0.8)) && near(f.world(Vec2(-0.7, -0.4)), fixed))
        f.resize(sx: 1, sy: 1, to: f.world(Vec2(-9, -9)))
        #expect(near(f.size, Vec2(0.05, 0.05)))
    }

    @Test func lidarSnap() {
        let cloud = (0..<50).map { 2.003 + Double($0 % 5) * 0.002 } + [1.9, 2.1, 2.2]
        #expect(abs(ContourSnap.densest(cloud, near: 2.04, tolerance: 0.05)! - 2.007) < 0.004)
        #expect(ContourSnap.densest(cloud, near: 2.3, tolerance: 0.05) == nil)
        #expect(ContourSnap.densest([1, 1, 1], near: 1, tolerance: 0.05) == nil)
    }

    @Test func cornerSnap() {
        let a = Vec2(0, 0), b = Vec2(4, 3)
        #expect(ContourSnap.corner(Vec2(3.97, 0.02), previous: a, next: b, tolerance: 0.05).point == Vec2(4, 0))
        // LiDAR-felület x = 3,9-nél; az y tengelyt a szomszéd sarok fogja.
        let points = (0..<40).map { Vec2(3.9, 0.01 * Double($0)) }
        let s = ContourSnap.corner(Vec2(3.88, 0.01), previous: a, next: b, points: points, tolerance: 0.04)
        #expect(near(s.point, Vec2(3.9, 0)) && s.key.contains("Lx"))
        let circle = ContourSnap.corner(Vec2(3.2, -0.3), previous: Vec2(0, 0), next: Vec2(4, 0), tolerance: 5)
        #expect(!circle.key.isEmpty)
    }

    @Test func wallOffsetSnap() {
        #expect(ContourSnap.offset(0.49, corners: [0.5, -1], points: [], tolerance: 0.02)?.offset == 0.5)
        let l = ContourSnap.offset(0.11, corners: [0.5], points: Array(repeating: 0.12, count: 20), tolerance: 0.02)
        #expect(l?.key == "LiDAR" && abs((l?.offset ?? 0) - 0.12) < 1e-9)
        #expect(ContourSnap.offset(0.3, corners: [0.5], points: [], tolerance: 0.02) == nil)
    }

    @Test func changes() {
        let old = box()
        var new = old
        do { let ok = new.setWallLength(0, to: 4.05); #expect(ok) }
        let list = WallChange.between(old, new)
        #expect(list.map(\.number) == [1, 3])
        #expect(list[0].text(fine: false) == "1. fal: 4,00 m → 4,05 m (+5 cm)")
        #expect(WallChange.difference(-0.004, fine: false) == "−4 mm")
        #expect(WallChange.areaText(12, 12.15) == "Terület: 12,00 m² → 12,15 m² (+0,15 m²)")
    }
}
