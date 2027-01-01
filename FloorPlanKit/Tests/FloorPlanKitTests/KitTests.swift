import CoreGraphics
import Foundation
import Testing
@testable import FloorPlanKit

struct RNG: RandomNumberGenerator {
    var s: UInt64
    mutating func next() -> UInt64 { s &+= 0x9E3779B97F4A7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) }
    mutating func gauss(_ s: Double) -> Double { s * (-2 * log(Double.random(in: 1e-12..<1, using: &self))).squareRoot() * cos(2 * .pi * Double.random(in: 0..<1, using: &self)) }
}
func rect(_ w: Double, _ h: Double) -> [Vec2] { [Vec2(0, 0), Vec2(w, 0), Vec2(w, h), Vec2(0, h)] }
func raw(_ a: Vec2, _ b: Vec2, id: UUID = UUID()) -> RawSurface {
    let m = (a + b) / 2, d = b - a
    return RawSurface(id: id, center: Vec3(m.x, 1.3, m.y), axis: Vec3(d.x, 0, d.y), width: length(d), height: 2.6)
}
func wallCloud(_ c: [Vec2], noise: Double, rng: inout RNG, y: ClosedRange<Double> = 0...2.6, step: Double = 0.02) -> [WeightedPoint] {
    c.indices.flatMap { i -> [WeightedPoint] in
        let a = c[i], b = c[(i + 1) % c.count], L = length(b - a), u = normalized(b - a), o = Vec2(u.y, -u.x)
        return stride(from: 0, to: L, by: step).flatMap { t in stride(from: y.lowerBound, to: y.upperBound, by: 0.05).map { yy in
            let p = a + u * t + o * rng.gauss(noise)
            return WeightedPoint(Vec3(p.x, yy, p.y))
        } }
    }
}

@Suite struct AssemblerTests {
    @Test func shuffledWallsCloseIntoRoom() throws {
        let l = [Vec2(0, 0), Vec2(5, 0), Vec2(5, 3), Vec2(3, 3), Vec2(3, 4), Vec2(0, 4)]
        var r = RawRoom()
        for i in [3, 0, 5, 2, 4, 1] { r.walls.append(i % 2 == 0 ? raw(l[i], l[(i + 1) % 6]) : raw(l[(i + 1) % 6], l[i])) }
        let host = r.walls[1].id
        r.windows = [RawSurface(parentID: host, center: Vec3(2, 1.6, 0), axis: Vec3(1, 0, 0), width: 1, height: 1.2)]
        let (room, y) = try RoomAssembler.assemble(r, name: "x")
        #expect(room.corners.count == 6); #expect(abs(room.area - 18) < 1e-6); #expect(abs(y) < 1e-6)
        #expect(Polygon.signedArea(room.corners) > 0)
        // Minden fal-azonosító a saját szakaszán maradt.
        for (i, w) in room.walls.enumerated() {
            let s = try #require(r.walls.first { $0.id == w.id })
            #expect(length(s.mid - (room.corners[i] + room.corners[(i + 1) % 6]) / 2) < 1e-6)
        }
        let o = try #require(room.openings.first), i = try #require(room.wallIndex(o.wallID))
        let c = room.corners[i] + (room.corners[(i + 1) % 6] - room.corners[i]) * o.position
        #expect(length(c - Vec2(2, 0)) < 1e-6); #expect(abs(o.sill - 1) < 1e-6)
    }
    @Test func missingWallBecomesVirtual() throws {
        let c = rect(4, 3)
        var r = RawRoom(); r.walls = (0..<3).map { raw(c[$0], c[$0 + 1]) }
        let room = try RoomAssembler.assemble(r, name: "x").room
        #expect(room.walls.filter(\.isVirtual).count == 1); #expect(abs(room.area - 12) < 1e-6)
    }
    @Test func partitionIsKeptOutOfOutline() throws {
        let c = rect(5, 4)
        var r = RawRoom(); r.floor = c
        r.walls = (0..<4).map { raw(c[$0], c[($0 + 1) % 4]) } + [raw(Vec2(2.5, 1), Vec2(2.5, 2.5))]
        let room = try RoomAssembler.assemble(r, name: "x").room
        #expect(abs(room.area - 20) < 1e-6); #expect(room.partitions.count == 1)
    }
    @Test func uselessInputThrows() { #expect(throws: AssemblyError.self) { try RoomAssembler.assemble(RawRoom(), name: "x") } }
}

@Suite struct RefinerTests {
    @Test func recoversTrueWallsDespiteFurnitureAndSkirting() {
        var rng = RNG(s: 7)
        let truth = rect(4.03, 3.02)
        let room = Room(name: "x", corners: [Vec2(0.02, -0.015), Vec2(4.0, 0.01), Vec2(4.01, 3.0), Vec2(-0.02, 3.03)], height: 2.6)
        var pts = wallCloud(truth, noise: 0.007, rng: &rng)
        pts += wallCloud(rect(4.03, 3.02).map { Vec2(min(max($0.x, 0.015), 4.015), min(max($0.y, 0.015), 3.005)) }, noise: 0.002, rng: &rng, y: 0...0.1)
        // Szekrény 5 cm-re az első fal előtt, a fal felét takarva.
        for t in stride(from: 0.3, to: 2.0, by: 0.02) { for y in stride(from: 0.2, to: 2, by: 0.05) { pts.append(WeightedPoint(Vec3(t, y, 0.05 + rng.gauss(0.004)))) } }
        let out = WallRefiner.refine(room, points: pts, floorY: 0)
        for (a, b) in zip(out.corners, truth) { #expect(length(a - b) < 0.004, "\(a) \(b)") }
        #expect(out.walls.allSatisfy { $0.quality?.grade != .weak })
    }
    @Test func fewPointsKeepRoomPlanResult() {
        let room = Room(name: "x", corners: rect(4, 3), height: 2.6)
        let out = WallRefiner.refine(room, points: [], floorY: 0)
        #expect(out.corners == room.corners); #expect(out.walls.allSatisfy { $0.quality?.grade == .weak })
    }
    @Test func openingStaysInPlaceWhenCornerMoves() {
        var rng = RNG(s: 3)
        var room = Room(name: "x", corners: rect(4, 3).map { $0 + Vec2($0.x == 0 ? 0.04 : 0, 0) }, height: 2.6)
        room.openings = [Opening(kind: .door, wallID: room.walls[0].id, position: 0.5, width: 0.9, height: 2.1)]
        let before = 0.04 + 0.5 * 3.96
        let out = WallRefiner.refine(room, points: wallCloud(rect(4, 3), noise: 0.005, rng: &rng), floorY: 0)
        #expect(abs(out.corners[0].x + out.openings[0].position * out.wallLength(0) - before) < 0.003)
    }
    @Test func cloudFindsFloorAndCeiling() {
        var rng = RNG(s: 9), c = PointCloud()
        for _ in 0..<3000 {
            c.add(Vec3(1, -1.4 + rng.gauss(0.005), 1), normal: Vec3(0, 1, 0)); c.add(Vec3(1, 1.25 + rng.gauss(0.005), 1), normal: Vec3(0, -1, 0))
        }
        #expect(abs(c.refinedFloor(near: -1.42)! + 1.4) < 0.002); #expect(abs(c.refinedCeiling(near: 1.2)! - 1.25) < 0.002)
        #expect(c.refinedFloor(near: 0) == nil)
        c.add(Vec3(.nan, 0, 0), normal: Vec3(1, 0, 0)); #expect(c.sampleCount == 0)
    }
}

@Suite struct MeasuringTests {
    @Test func planeDistance() throws {
        var rng = RNG(s: 5)
        func patch(_ d: Double) -> [Vec3] { (0..<2000).map { _ in
            let n = normalized(Vec3(0.6, 0.02, 0.8)), u = normalized(Vec3(0.8, 0, -0.6)), v = Vec3(0, 1, 0)
            return n * (d + rng.gauss(0.006)) + u * Double.random(in: -0.2...0.2, using: &rng) + v * Double.random(in: -0.2...0.2, using: &rng)
        } }
        let a = try #require(PlaneFit.fit(patch(-1.2))), b = try #require(PlaneFit.fit(patch(2.345)))
        #expect(abs(PlaneFit.distance(a, b)! - 3.545) < 0.004)
        #expect(PlaneFit.distance(a, Plane(center: .zero, normal: Vec3(0, 1, 0), rms: 0, count: 1)) == nil)
    }
    @Test func laserStretchesRoomEvenly() {
        var r = Room(name: "x", corners: rect(4, 3), height: 2.6)
        r.measurements = [Measurement(target: .wall(r.walls[0].id), value: 4.03, source: .laser)]
        let c = Adjustment.apply(to: &r)
        #expect(abs(r.wallLength(0) - 4.03) < 0.002); #expect(abs(r.wallLength(2) - 4.03) < 0.008); #expect(abs(r.wallLength(1) - 3) < 0.002)
        #expect(!c[0].isSuspicious)
        r.measurements = []; Adjustment.apply(to: &r)
        #expect(zip(r.corners, r.scannedCorners).allSatisfy { length($0 - $1) < 1e-6 })
    }
    @Test func diagonalAndRepeats() {
        var r = Room(name: "x", corners: rect(4, 3), height: 2.6)
        r.measurements = [Measurement(target: .diagonal(0, 2), value: 5.02, source: .laser),
                          Measurement(target: .wall(r.walls[0].id), value: 4.00, source: .laser), Measurement(target: .wall(r.walls[0].id), value: 4.03, source: .arPoint)]
        Adjustment.apply(to: &r)
        #expect(abs(length(r.corners[2] - r.corners[0]) - 5.02) < 0.004); #expect(abs(r.wallLength(0) - 4.0) < 0.004)
    }
    @Test func grossErrorsAreFlagged() {
        var r = Room(name: "x", corners: rect(4, 3), height: 2.6)
        r.measurements = [Measurement(target: .wall(r.walls[0].id), value: 4.4, source: .laser)]
        #expect(Adjustment.apply(to: &r)[0].isSuspicious)
        r.measurements = [Measurement(target: .wall(r.walls[0].id), value: 4.0, source: .laser), Measurement(target: .wall(r.walls[0].id), value: 4.05, source: .laser)]
        #expect(Adjustment.apply(to: &r).contains { $0.isSuspicious })
    }
    @Test func squaringOnlyNearRightAngles() {
        var r = Room(name: "x", corners: [Vec2(0, 0), Vec2(4, 0.05), Vec2(3.96, 3), Vec2(0, 3)], height: 2.6)
        r.squared = true; Adjustment.apply(to: &r)
        for i in 0..<4 { let c = r.corners; #expect(abs(dot(normalized(c[(i + 1) % 4] - c[i]), normalized(c[(i + 2) % 4] - c[(i + 1) % 4]))) < 0.002) }
        var bay = Room(name: "x", corners: [Vec2(0, 0), Vec2(3, 0), Vec2(4, 1), Vec2(4, 3), Vec2(0, 3)], height: 2.6)
        bay.squared = true; Adjustment.apply(to: &bay)
        #expect(zip(bay.corners, bay.scannedCorners).allSatisfy { length($0 - $1) < 1e-3 })
    }
    @Test func calibration() {
        #expect(Calibration().scale == 1)
        #expect(abs(Calibration(pairs: [.init(raw: 4, reference: 4.02), .init(raw: 3, reference: 3.015), .init(raw: 3, reference: 5)]).scale - 1.005) < 1e-9)
    }
}

@Suite struct ExportTests {
    @Test func layoutThicknessAndDuplicates() {
        var a = Room(name: "a", corners: rect(3, 3), height: 2.6), b = Room(name: "b", corners: rect(3, 3), height: 2.6)
        b.placement.offset = Vec2(3.12, 0)
        a.openings = [Opening(kind: .door, wallID: a.walls[1].id, position: 0.5, width: 0.9, height: 2)]
        b.openings = [Opening(kind: .door, wallID: b.walls[3].id, position: 0.5, width: 0.9, height: 2)]
        let l = LevelLayout(rooms: [a, b])
        #expect(abs(l.rooms[0].edges[1].thickness - 0.12) < 1e-9); #expect(abs(l.rooms[0].edges[0].thickness - 0.1) < 1e-9)
        #expect(l.rooms.flatMap(\.openings).filter(\.isDuplicate).count == 1)
        #expect(l.wall(at: Vec2(2.95, 1.5), tolerance: 0.2)?.wall == a.walls[1].id); #expect(l.room(at: Vec2(4, 1)) == b.id)
    }
    @Test func placementRoundTrip() {
        let r = Rigid2.rotation(.pi / 2, around: Vec2(1, 1))
        #expect(length(r.apply(Vec2(2, 1)) - Vec2(1, 2)) < 1e-9)
        #expect(length(r.then(Rigid2(offset: Vec2(1, 0))).apply(Vec2(1, 1)) - Vec2(2, 1)) < 1e-9)
    }
    @Test func csvEscapesAndUsesHungarianFormat() {
        var p = Project(name: "p", levels: [Level(name: "Alsó; szint", rooms: [Room(name: "Ő \"szoba\"", corners: rect(4, 3), height: 2.6)])])
        p.levels.append(Level(name: "üres"))
        let f = CSVExport.files(p, thickness: 0.1)
        #expect(f[0].content.hasPrefix("\u{FEFF}Szint;")); #expect(f[0].content.contains("\"Alsó; szint\";\"Ő \"\"szoba\"\"\";12,000;14,000;2,600"))
        #expect(f[1].content.components(separatedBy: "\r\n").count == 6)
    }
    @Test func dxfIsNotMirroredAndAscii() {
        let l = Level(name: "l", rooms: [Room(name: "Fürdő", corners: rect(4, 3), height: 2.6)])
        let d = DXFExport.make(l, thickness: 0.1)
        #expect(d.utf8.allSatisfy { $0 < 128 }); #expect(d.contains("F\\U+00FCrd\\U+0151")); #expect(d.contains("20\r\n-3.0000")); #expect(d.hasSuffix("EOF\r\n"))
        #expect(d.components(separatedBy: "\r\n").count % 2 == 1)
    }
    @Test func scaleFitting() {
        #expect(PDFExport.fit(Vec2(8, 6), paper: .a4, requested: 50) == .init(scale: 50, landscape: false, matchesRequest: true))
        let f = PDFExport.fit(Vec2(20, 15), paper: .a4, requested: 50)
        #expect(f.scale == 125 && !f.matchesRequest)
    }
    @Test func samplesRender() throws {
        let p = SampleData.project()
        let pdf = PDFExport.make(p, paper: .a4, scale: nil, thickness: 0.1, options: .init())
        let doc = try #require(CGPDFDocument(CGDataProvider(data: pdf as CFData)!)); #expect(doc.numberOfPages == 1)
        let png = try #require(PDFExport.png(p.levels[0], thickness: 0.1, options: .init()))
        if let dir = ProcessInfo.processInfo.environment["OUT"] {
            try pdf.write(to: URL(filePath: dir + "/minta.pdf")); try png.write(to: URL(filePath: dir + "/minta.png"))
        }
        #expect(PDFExport.png(Level(name: "üres"), thickness: 0.1, options: .init()) == nil)
        #expect(try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p)) == p)
    }
    @Test func parsing() { #expect(Format.parse(" 4,25") == 4.25); #expect(Format.parse("-1") == nil); #expect(Format.parse("x") == nil) }
}
