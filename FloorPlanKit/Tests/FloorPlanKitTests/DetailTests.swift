import Foundation
import Testing
@testable import FloorPlanKit

private struct DetailRNG: RandomNumberGenerator {
    var s: UInt64
    mutating func next() -> UInt64 {
        s &+= 0x9E3779B97F4A7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func gauss() -> Double { (-2 * log(max(1e-12, unit()))).squareRoot() * cos(2 * .pi * unit()) }
}

private let H = 2.6
/// 4 × 3 m-es szoba; a 0. fal az y = 0 (kifelé -y).
private let box = [Vec2(0, 0), Vec2(4, 0), Vec2(4, 3), Vec2(0, 3)]

private struct Cloud {
    var pts: [WeightedPoint] = []
    var rng: DetailRNG
    var step = 0.02
    init(seed: UInt64 = 1) { rng = DetailRNG(s: seed) }

    /// Függőleges lap az `a`–`b` alaprajzi szakasz fölött; `skip` a kihagyott (hossz, magasság) tartomány.
    mutating func face(_ a: Vec2, _ b: Vec2, _ y0: Double = 0, _ y1: Double = H, sigma: Double = 0.006,
                       skip: (Double, Double) -> Bool = { _, _ in false }) {
        let d = b - a, L = length(d)
        guard L > 0.005, y1 - y0 > 0.005 else { return }
        let u = d / L, n = Vec2(u.y, -u.x)
        let nt = max(1, Int((L / step).rounded())), ny = max(1, Int(((y1 - y0) / step).rounded()))
        for i in 0..<nt {
            for j in 0..<ny {
                let t = (Double(i) + 0.2 + 0.6 * rng.unit()) * L / Double(nt)
                let y = y0 + (Double(j) + 0.2 + 0.6 * rng.unit()) * (y1 - y0) / Double(ny)
                if skip(t, y) { continue }
                let p = a + u * t + n * (rng.gauss() * sigma)
                pts.append(WeightedPoint(Vec3(p.x, y, p.y), weight: 3))
            }
        }
    }
    mutating func outline(_ c: [Vec2], skipWall: Set<Int> = []) {
        for i in c.indices where !skipWall.contains(i) { face(c[i], c[(i + 1) % c.count]) }
    }
    var scan: ScanPoints { ScanPoints(points: pts) }
}

private func room(_ c: [Vec2] = box) -> Room { Room(name: "R", corners: c, height: H) }

/// A 0. fal a [t0, t1] × [y0, y1] téglalapon `depth` mélyen (pozitív = kifelé) elmozdul.
private func detail(_ c: inout Cloud, t0: Double, t1: Double, depth: Double, y0: Double = 0, y1: Double = H) {
    c.face(Vec2(0, 0), Vec2(4, 0)) { t, y in t > t0 && t < t1 && y > y0 && y < y1 }
    let s = -depth
    c.face(Vec2(t0, s), Vec2(t1, s), y0, y1)
    if t0 > 0 { c.face(Vec2(t0, 0), Vec2(t0, s), y0, y1) }
    if t1 < 4 { c.face(Vec2(t1, s), Vec2(t1, 0), y0, y1) }
}

private func scene(_ t0: Double, _ t1: Double, _ depth: Double, y0: Double = 0, y1: Double = H, seed: UInt64 = 1) -> Cloud {
    var c = Cloud(seed: seed)
    c.outline(box, skipWall: [0])
    detail(&c, t0: t0, t1: t1, depth: depth, y0: y0, y1: y1)
    return c
}

private func check(_ s: DetailSuggestion, _ kind: DetailSuggestion.Kind, _ t0: Double, _ t1: Double, _ depth: Double,
                   tol: Double = 0.02) {
    #expect(s.kind == kind)
    #expect(abs(s.a.x - t0) <= tol && abs(s.b.x - t1) <= tol, "a \(s.a.x) b \(s.b.x)")
    #expect(abs(s.depth - depth) <= tol, "depth \(s.depth)")
    #expect(length(Vec2(s.a.y, s.b.y)) < 0.01)
}

@Suite struct DetectorTests {
    @Test func plainRoom() {
        var c = Cloud()
        c.outline(box)
        #expect(DetailDetector.detect(room(), points: c.scan).isEmpty)
    }

    @Test func noFalsePositives() {
        // Szegélyléc, képkeret, ablakkáva és ajtón át látott tárgyak.
        var c = Cloud(seed: 2)
        c.outline(box, skipWall: [0, 2])
        c.face(Vec2(0, 0.018), Vec2(4, 0.018), 0, 0.09)
        c.face(Vec2(1, 0.025), Vec2(1.8, 0.025), 1.3, 1.9)
        detail(&c, t0: 2.4, t1: 3.4, depth: 0.2, y0: 0.9, y1: 2.1)
        c.face(box[2], box[3]) { t, y in t > 1 && t < 1.9 && y < 2.05 }
        c.face(Vec2(3, 3.6), Vec2(2.1, 3.6), 0, 2.0)
        var r = room()
        r.openings = [Opening(kind: .window, wallID: r.walls[0].id, position: 2.9 / 4, width: 1, height: 1.2, sill: 0.9),
                      Opening(kind: .door, wallID: r.walls[2].id, position: 1.45 / 4, width: 0.9, height: 2.05)]
        #expect(DetailDetector.detect(r, points: c.scan).isEmpty)
    }

    @Test func wardrobes() {
        // 2 m-es szekrény (doboz nélkül) és mennyezetig érő (dobozzal).
        var c = Cloud(seed: 3)
        c.outline(box, skipWall: [0])
        c.face(Vec2(0, 0), Vec2(4, 0)) { t, _ in t > 0.3 && t < 1.5 || t > 2.2 && t < 3.4 }
        for (t0, t1, h) in [(0.3, 1.5, 2.0), (2.2, 3.4, H)] {
            c.face(Vec2(t0, 0.6), Vec2(t1, 0.6), 0, h)
            c.face(Vec2(t0, 0), Vec2(t0, 0.6), 0, h)
            c.face(Vec2(t1, 0.6), Vec2(t1, 0), 0, h)
        }
        var r = room()
        r.furniture = [Furniture(name: "Szekrény", center: Vec2(2.8, 0.3), size: Vec2(1.2, 0.6), angle: 0, height: H)]
        #expect(DetailDetector.detect(r, points: c.scan).isEmpty)
    }

    @Test func mirrorAndCurtain() {
        var c = Cloud(seed: 4)
        c.outline(box, skipWall: [0, 2])
        c.face(Vec2(0, 0), Vec2(4, 0)) { t, y in t > 1 && t < 2 && y > 0.8 && y < 1.9 }
        // Tükör: a fal mögött szórt pontok és egy távoli lap.
        for _ in 0..<3000 {
            c.pts.append(WeightedPoint(Vec3(1 + c.rng.unit(), 0.8 + 1.1 * c.rng.unit(), -0.05 - 1.5 * c.rng.unit())))
        }
        c.face(Vec2(1, -1.4), Vec2(2, -1.4), 0.8, 1.9)
        // Hullámos függöny a 2. fal előtt.
        c.face(box[2], box[3]) { t, _ in t > 1 && t < 3 }
        var x = 1.0
        while x < 3 { c.face(Vec2(4 - x, 2.9 - 0.04 * sin(x * 40)), Vec2(4 - x - 0.02, 2.9 - 0.04 * sin((x + 0.02) * 40))); x += 0.02 }
        #expect(DetailDetector.detect(room(), points: c.scan).isEmpty)
    }

    @Test(arguments: [UInt64(1), 7, 23]) func recess(seed: UInt64) throws {
        let s = DetailDetector.detect(room(), points: scene(1.23, 1.53, 0.15, seed: seed).scan)
        try #require(s.count == 1)
        check(s[0], .recess, 1.23, 1.53, 0.15)
        #expect(s[0].confidence >= 0.7 && s[0].sill == 0 && s[0].height == H)
    }

    @Test(arguments: [UInt64(1), 7, 23]) func pilasters(seed: UInt64) throws {
        for (t0, t1) in [(0.0, 0.12), (1.87, 1.99), (3.88, 4.0)] {
            let s = DetailDetector.detect(room(), points: scene(t0, t1, -0.10, seed: seed).scan)
            try #require(s.count == 1, "\(t0): \(s)")
            if t0 == 0 || t1 == 4 {
                // A sarokpillér a szomszéd falról nézve is leírható (10 széles, 12 mély).
                let b = Bounds2([s[0].a, s[0].b])
                if b.size.y > b.size.x {
                    #expect(s[0].kind == .projection && abs(s[0].width - 0.10) <= 0.02 && abs(s[0].depth - 0.12) <= 0.02)
                    continue
                }
            }
            check(s[0], .projection, t0, t1, 0.10)
            #expect(s[0].confidence >= 0.7)
        }
    }

    @Test(arguments: [UInt64(1), 7, 23]) func niche(seed: UInt64) throws {
        let s = DetailDetector.detect(room(), points: scene(1.62, 2.02, 0.15, y0: 1.4, y1: 1.8, seed: seed).scan)
        try #require(s.count == 1, "\(s)")
        check(s[0], .niche, 1.62, 2.02, 0.15, tol: 0.03)
        #expect(abs(s[0].sill - 1.4) <= 0.03 && abs(s[0].height - 0.4) <= 0.03, "\(s[0].sill) \(s[0].height)")
        #expect(s[0].confidence >= 0.7)
    }

    @Test func rotatedRoom() throws {
        let m = Rigid2(angle: 28 * .pi / 180, offset: Vec2(1.3, -0.7))
        var c = scene(1.23, 1.53, 0.15)
        c.pts = c.pts.map {
            let p = m.apply(Vec2($0.position.x, $0.position.z))
            return WeightedPoint(Vec3(p.x, $0.position.y, p.y), weight: $0.weight)
        }
        let s = DetailDetector.detect(room(box.map(m.apply)), points: c.scan)
        try #require(s.count == 1)
        #expect(s[0].kind == .recess)
        #expect(length(s[0].a - m.apply(Vec2(1.23, 0))) < 0.02 && length(s[0].b - m.apply(Vec2(1.53, 0))) < 0.02)
        #expect(abs(s[0].depth - 0.15) < 0.01)
    }

    @Test func wallOffsetBySmallError() throws {
        // A kontúr 1,5 cm-rel a valódi fal előtt van.
        let r = room([Vec2(0, 0.015), Vec2(4, 0.015), Vec2(4, 3), Vec2(0, 3)])
        let s = DetailDetector.detect(r, points: scene(1.23, 1.53, 0.15).scan)
        try #require(s.count == 1)
        #expect(abs(s[0].depth - 0.15) < 0.01 && abs(s[0].width - 0.3) < 0.02)
    }

    @Test func largeCloudTiming() {
        var c = scene(1.23, 1.53, 0.15)
        var extra = Cloud(seed: 9)
        extra.step = 0.0095
        extra.outline(box)
        c.pts += extra.pts
        let start = Date()
        _ = DetailDetector.detect(room(), points: c.scan)
        print("detect: \(c.pts.count) pont, \(Date().timeIntervalSince(start)) s")
    }
}

@Suite struct ContourEditTests {
    @Test func acceptDetected() throws {
        for (t0, t1, d, count, area) in [(1.23, 1.53, 0.15, 8, 12 + 0.045), (1.87, 1.99, -0.10, 8, 12 - 0.012),
                                         (0.0, 0.12, -0.10, 6, 12 - 0.012)] {
            var r = room()
            r.suggestions = DetailDetector.detect(r, points: scene(t0, t1, d).scan)
            let s = try #require(r.suggestions?.first)
            let x1 = r.accept(s)
            #expect(x1)
            #expect(r.corners.count == count && r.walls.count == count)
            #expect(abs(r.area - area) < 0.006, "\(r.area)")
            #expect(r.suggestions?.isEmpty == true && r.original != nil)
        }
        var r = room()
        r.suggestions = DetailDetector.detect(r, points: scene(1.62, 2.02, 0.15, y0: 1.4, y1: 1.8).scan)
        let s = try #require(r.suggestions?.first)
        let x2 = r.accept(s)
        #expect(x2)
        let o = try #require(r.openings.first)
        #expect(r.corners.count == 4 && o.kind == .niche && o.wallID == r.walls[0].id)
        #expect(abs(o.position - 1.82 / 4) < 0.006 && abs(o.width - 0.4) < 0.03 && abs((o.depth ?? 0) - 0.15) < 0.01)
        r.restoreOriginal()
        #expect(r.openings.isEmpty && r.suggestions?.count == 1 && r.original == nil)
    }

    @Test func acceptWithoutWall() {
        var r = room()
        let s = DetailSuggestion(kind: .recess, a: Vec2(1, 0.5), b: Vec2(1.3, 0.5), depth: 0.1, sill: 0, height: H, confidence: 1)
        let before = r
        let x3 = r.accept(s)
        #expect(!x3 && r == before)
    }

    @Test func invalidEditsLeaveRoomUntouched() {
        var r = room()
        r.measurements = [Measurement(target: .wall(r.walls[0].id), value: 4.01, source: .laser)]
        Adjustment.apply(to: &r)
        let before = r
        let x4 = r.moveCorner(0, to: Vec2(5, 4))
        #expect(!x4)
        let x5 = r.moveCorner(1, to: r.corners[0])
        #expect(!x5)
        let x6 = r.moveCorner(9, to: .zero)
        #expect(!x6)
        let x7 = r.insertCorner(onWall: 0, at: 0.001)
        #expect(x7 == nil)
        let x8 = r.insertCorner(onWall: 0, at: 9)
        #expect(x8 == nil)
        let x9 = r.moveWall(0, by: -3.2)
        #expect(!x9)
        let x10 = r.addJog(onWall: 0, start: 3.8, width: 0.5, depth: 0.1)
        #expect(!x10)
        let x11 = r.addJog(onWall: 0, start: 1, width: 0.5, depth: -3.5)
        #expect(!x11)
        #expect(r == before)
        var t = room([Vec2(0, 0), Vec2(4, 0), Vec2(0, 3)])
        let x12 = t.removeCorner(0)
        #expect(!x12 && t.original == nil)
    }

    @Test func insertRemoveAndRemap() throws {
        var r = room()
        let id = r.walls[0].id
        r.walls[0].quality = WallQuality(points: 1, rms: 0, coverage: 1, shift: 0, grade: .good)
        r.measurements = [Measurement(target: .wall(id), value: 4, source: .laser),
                          Measurement(target: .wall(r.walls[2].id), value: 4, source: .laser),
                          Measurement(target: .diagonal(1, 3), value: 5, source: .tape)]
        r.openings = [Opening(kind: .door, wallID: id, position: 0.125, width: 0.6, height: 2)]
        let x13 = r.insertCorner(onWall: 0, at: 1.5)
        #expect(x13 == 1)
        #expect(r.walls.count == 5 && r.walls[1].id == id && r.walls[1].quality != nil && r.walls[0].quality == nil)
        #expect(r.measurements.map(\.target) == [.wall(r.walls[3].id), .diagonal(2, 4)])
        #expect(r.openings[0].wallID == r.walls[0].id && abs(r.openings[0].position - 0.5 / 1.5) < 1e-3)
        let x14 = r.removeCorner(1)
        #expect(x14)
        #expect(r.walls.count == 4 && r.walls[0].id == id && abs(r.openings[0].position - 0.125) < 1e-3)
        let x15 = r.removeCorner(1)
        #expect(x15)
        #expect(r.measurements.count == 1 && r.openings.count == 1)
        r.restoreOriginal()
        #expect(r.walls.count == 4 && r.measurements.count == 3 && r.original == nil && abs(r.area - 12) < 1e-3)
    }

    @Test func moveWallAndCorner() {
        var r = room()
        r.measurements = [Measurement(target: .wall(r.walls[0].id), value: 4, source: .laser),
                          Measurement(target: .wall(r.walls[1].id), value: 3, source: .laser)]
        r.openings = [Opening(kind: .window, wallID: r.walls[1].id, position: 0.5, width: 1, height: 1, sill: 1)]
        let x16 = r.moveWall(0, by: 0.5)
        #expect(x16)
        #expect(abs(r.area - 14) < 1e-3 && r.measurements.map(\.target) == [.wall(r.walls[0].id)])
        // Az ablak a helyén marad: y = 1,5 a -0,5…3 falon.
        #expect(abs(r.openings[0].position - 2 / 3.5) < 1e-3)
        let x17 = r.moveCorner(2, to: Vec2(4.5, 3))
        #expect(x17)
        #expect(abs(r.corners[2].x - 4.5) < 0.01 && r.original?.corners == box)
    }

    @Test func jogs() {
        var r = room()
        r.openings = [Opening(kind: .window, wallID: r.walls[0].id, position: 0.5, width: 0.4, height: 1, sill: 1)]
        let x18 = r.addJog(onWall: 0, start: 1.5, width: 1, depth: 0.2)
        #expect(x18)
        #expect(r.corners.count == 8 && abs(r.area - 12.2) < 1e-3)
        #expect(r.openings[0].wallID == r.walls[2].id && abs(r.openings[0].position - 0.5) < 1e-3)
        var c = room()
        let x19 = c.addJog(onWall: 0, start: 0.02, width: 0.5, depth: 0.2)
        #expect(x19)
        #expect(c.corners.count == 6 && abs(c.area - 12.104) < 1e-3)
        var e = room()
        let x20 = e.addJog(onWall: 0, start: 3.5, width: 0.5, depth: -0.2)
        #expect(x20)
        #expect(e.corners.count == 6 && abs(e.area - 11.9) < 1e-3)
        var w = room()
        let x21 = w.addJog(onWall: 0, start: 0, width: 4, depth: 0.2)
        #expect(x21)
        #expect(w.corners.count == 4 && abs(w.area - 12.8) < 1e-3)
        // Kettéosztott fal egyik felének eltolása lépcsőt ad.
        var h = room()
        let x22 = h.insertCorner(onWall: 0, at: 2)
        #expect(x22 == 1)
        let x23 = h.moveWall(0, by: 0.2)
        #expect(x23)
        #expect(h.corners.count == 6 && abs(h.area - 12.4) < 1e-3)
    }
}

@Suite struct ScanPointsTests {
    @Test func roundTripAndCorrupt() throws {
        let s = ScanPoints(points: [WeightedPoint(Vec3(1.5, 0.25, -2), weight: 3), WeightedPoint(Vec3(0, 1, 2))])
        let d = s.encoded()
        let r = try #require(ScanPoints(data: d))
        #expect(r.points.map(\.position) == s.points.map(\.position) && r.points.map(\.weight) == [3, 1])
        #expect(ScanPoints(data: ScanPoints(points: []).encoded())?.points.isEmpty == true)
        #expect(ScanPoints(data: Data()) == nil)
        #expect(ScanPoints(data: d.dropLast()) == nil)
        #expect(ScanPoints(data: d + [0]) == nil)
        var bad = d; bad[0] = 0
        #expect(ScanPoints(data: bad) == nil)
        bad = d; bad[4] = 9
        #expect(ScanPoints(data: bad) == nil)
        bad = d; bad.replaceSubrange(12..<16, with: [0, 0, 0xC0, 0x7F])
        #expect(ScanPoints(data: bad) == nil)
        // Szelet (nem nulla kezdőindex) is olvasható.
        #expect(ScanPoints(data: (Data([9]) + d).dropFirst())?.points.count == 2)
    }
}
