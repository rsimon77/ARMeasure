import Foundation
import simd

/// A javított alaprajzból felhúzott egyszerű 3D-modell. y felfelé, x és z az alaprajz x és y tengelye, méterben.
/// Minden test zárt háló, az óramutatóval ellentétes körüljárású (kifelé mutató normálisú) háromszögekkel.
public struct PlanMesh: Sendable {
    public enum Kind: String, Sendable, CaseIterable { case floor, ceiling, wall, glass, furniture }
    public struct Solid: Sendable {
        public var kind: Kind
        public var positions: [SIMD3<Float>] = [], indices: [UInt32] = []
        /// Falnál (és ablaküvegnél) egy pont a belső oldalon és a kifelé mutató irány.
        public var wall: (point: SIMD2<Float>, out: SIMD2<Float>)?

        public func normal(_ triangle: Int) -> SIMD3<Float> {
            let a = positions[Int(indices[3 * triangle])], b = positions[Int(indices[3 * triangle + 1])], c = positions[Int(indices[3 * triangle + 2])]
            return simd_normalize(simd_cross(b - a, c - a))
        }
        public var volume: Float {
            stride(from: 0, to: indices.count, by: 3).reduce(0) {
                $0 + simd_dot(positions[Int(indices[$1])], simd_cross(positions[Int(indices[$1 + 1])], positions[Int(indices[$1 + 2])])) / 6
            }
        }
    }
    public var solids: [Solid] = []

    public func volume(_ kind: Kind) -> Float { solids.filter { $0.kind == kind }.reduce(0) { $0 + $1.volume } }

    // MARK: Szoba és szint

    /// Egy szoba a saját (szoba-) koordinátáiban. `bottoms`: a bútorok aljának magassága, ahol ismert.
    public static func room(_ room: Room, thickness: Double, bottoms: [UUID: Double] = [:]) -> PlanMesh {
        var mesh = PlanMesh()
        let c = room.corners, n = c.count
        guard n > 2, room.walls.count == n else { return mesh }
        let walls = (0..<n).map { i -> Side in
            let a = c[i], b = c[(i + 1) % n], len = length(b - a), wall = room.walls[i]
            let holes = room.openings.filter { $0.wallID == wall.id }.map { o -> Hole in
                let half = min(o.width, len) / 2, mid = max(half, min(len - half, o.position * len))
                return Hole(o, from: mid - half, to: mid + half, thickness: thickness)
            }
            return Side(a: a, b: b, thickness: thickness, isVirtual: wall.isVirtual, holes: holes)
        }
        let furniture = room.furniture.map { f -> Box in
            let t = Rigid2(angle: f.angle, offset: f.center), h = f.size / 2
            return Box(outline: [Vec2(-h.x, -h.y), Vec2(h.x, -h.y), Vec2(h.x, h.y), Vec2(-h.x, h.y)].map(t.apply),
                       bottom: bottoms[f.id] ?? 0, height: f.height)
        }
        mesh.add(corners: c, walls: walls, partitions: room.partitions.map { ($0.a, $0.b) }, furniture: furniture,
                 height: room.height, thickness: thickness)
        return mesh
    }

    /// Egy szint összes szobája a tervre helyezve. A szomszéd szobák közös falából mindkettő a fele vastagságot kapja.
    public static func level(_ rooms: [Room], thickness: Double) -> PlanMesh {
        let layout = LevelLayout(rooms: rooms.filter { $0.corners.count > 2 && $0.walls.count == $0.corners.count },
                                 defaultThickness: thickness)
        var mesh = PlanMesh()
        for (i, r) in layout.rooms.enumerated() {
            let walls = r.edges.map { e -> Side in
                let t = e.thicknessMeasured ? e.thickness / 2 : e.thickness
                var holes: [Hole] = []
                for (j, other) in layout.rooms.enumerated() {
                    for o in other.openings where j == i ? o.opening.wallID == e.wallID : o.opening.kind != .niche {
                        // A szomszédból látott nyílás a mi falunkat is áttöri.
                        if j != i {
                            let gap = dot(o.a - e.a, e.out)
                            guard dot(o.out, e.out) < -0.985, gap > -0.05, gap < 0.6 else { continue }
                        }
                        let u = dot(o.a - e.a, e.dir), v = dot(o.b - e.a, e.dir)
                        guard max(u, v) > 0.05, min(u, v) < e.length - 0.05 else { continue }
                        holes.append(Hole(o.opening, from: min(u, v), to: max(u, v), thickness: t))
                    }
                }
                return Side(a: e.a, b: e.b, thickness: t, isVirtual: e.isVirtual, holes: holes)
            }
            mesh.add(corners: r.corners, walls: walls, partitions: r.partitions,
                     furniture: zip(r.furniture, r.room.furniture).map { Box(outline: $0.outline, bottom: 0, height: $1.height) },
                     height: r.room.height, thickness: thickness)
        }
        return mesh
    }

    // MARK: Építés

    private struct Hole {
        var kind: Opening.Kind
        var from, to, bottom, top: Double
        /// A fal belső síkjától mért mélység.
        var depth: Double
        init(_ o: Opening, from: Double, to: Double, thickness: Double) {
            kind = o.kind; self.from = from; self.to = to; bottom = o.sill; top = o.sill + o.height
            depth = o.kind == .niche ? min(o.depth ?? 0.15, thickness * 0.85) : thickness
        }
    }
    private struct Side { var a, b: Vec2, thickness: Double, isVirtual: Bool, holes: [Hole] }
    private struct Box { var outline: [Vec2], bottom, height: Double }

    private mutating func add(corners: [Vec2], walls: [Side], partitions: [(Vec2, Vec2)], furniture: [Box], height: Double, thickness: Double) {
        solids.append(Self.prism(.floor, corners, -0.05, 0))
        solids.append(Self.prism(.ceiling, corners, height, height + 0.02))
        let n = walls.count
        for (i, w) in walls.enumerated() {
            let len = length(w.b - w.a)
            guard !w.isVirtual, len > 0.01, w.thickness > 0.001, height > 0.01 else { continue }
            let dir = (w.b - w.a) / len, out = Vec2(dir.y, -dir.x)
            // Sarkalás: a két fal külső síkjának metszéspontja, hogy a sarkoknál ne legyen rés és átfedés.
            func corner(_ point: Vec2, _ other: Side) -> Vec2 {
                let l = length(other.b - other.a)
                if !other.isVirtual, l > 0.01 {
                    let d = (other.b - other.a) / l, o = Vec2(d.y, -d.x)
                    if let p = intersect(point + out * w.thickness, dir, point + o * other.thickness, d),
                       length(p - point) < 4 * max(w.thickness, other.thickness) { return p }
                }
                return point + out * w.thickness
            }
            let start = corner(w.a, walls[(i + n - 1) % n]), end = corner(w.b, walls[(i + 1) % n])
            // A nyílások nem érhetnek bele a sarkalásba.
            let low = max(0, dot(start - w.a, dir)) + 0.002, high = len + min(0, dot(end - w.b, dir)) - 0.002
            let holes = w.holes.compactMap { h -> Hole? in
                var h = h
                h.from = max(low, h.from); h.to = min(high, h.to); h.bottom = max(0, h.bottom); h.top = min(height, h.top)
                return h.to - h.from > 0.01 && h.top - h.bottom > 0.01 && h.depth > 0.001 ? h : nil
            }
            let us = Self.cuts([0, len] + holes.flatMap { [$0.from, $0.to] })
            let hs = Self.cuts([0, height] + holes.flatMap { [$0.bottom, $0.top] })
            let ds = Self.cuts([0, w.thickness] + holes.map { min($0.depth, w.thickness) })
            func point(_ u: Int, _ h: Int, _ d: Int) -> SIMD3<Float> {
                let f = ds[d] / w.thickness
                let p = u == 0 ? w.a + (start - w.a) * f : u == us.count - 1 ? w.b + (end - w.b) * f : w.a + dir * us[u] + out * ds[d]
                return SIMD3(Float(p.x), Float(hs[h]), Float(p.y))
            }
            func solid(_ u: Int, _ h: Int, _ d: Int) -> Bool {
                guard u >= 0, h >= 0, d >= 0, u < us.count - 1, h < hs.count - 1, d < ds.count - 1 else { return false }
                let cu = (us[u] + us[u + 1]) / 2, ch = (hs[h] + hs[h + 1]) / 2, cd = (ds[d] + ds[d + 1]) / 2
                return !holes.contains { cu > $0.from && cu < $0.to && ch > $0.bottom && ch < $0.top && cd < $0.depth }
            }
            var wall = Self.grid((us.count - 1, hs.count - 1, ds.count - 1), point: point, solid: solid,
                                 axes: (SIMD3(Float(dir.x), 0, Float(dir.y)), SIMD3(0, 1, 0), SIMD3(Float(out.x), 0, Float(out.y))))
            wall.wall = (SIMD2(Float(w.a.x), Float(w.a.y)), SIMD2(Float(out.x), Float(out.y)))
            solids.append(wall)
            for h in holes where h.kind == .window {
                let quad = [(h.from, 0.45), (h.to, 0.45), (h.to, 0.55), (h.from, 0.55)].map { w.a + dir * $0.0 + out * ($0.1 * w.thickness) }
                var glass = Self.prism(.glass, quad, h.bottom, h.top)
                glass.wall = wall.wall
                solids.append(glass)
            }
        }
        for (a, b) in partitions where length(b - a) > 0.01 {
            let side = normalized(Vec2(b.y - a.y, a.x - b.x)) * (thickness / 2)
            solids.append(Self.prism(.wall, [a + side, b + side, b - side, a - side], 0, height))
        }
        for f in furniture where f.height > 0.001 && Polygon.area(f.outline) > 1e-6 {
            solids.append(Self.prism(.furniture, f.outline, f.bottom, f.bottom + f.height))
        }
    }

    /// Rendezett metszéspontok; a 0,1 mm-nél közelebbiek egybeesnek.
    private static func cuts(_ values: [Double]) -> [Double] {
        values.sorted().reduce(into: []) { if $0.isEmpty || $1 - $0[$0.count - 1] > 1e-4 { $0.append($1) } }
    }

    /// Cellarácsból a tömör cellák határfelülete; a csúcsok közösek, ezért a háló zárt.
    private static func grid(_ count: (Int, Int, Int), point: (Int, Int, Int) -> SIMD3<Float>, solid: (Int, Int, Int) -> Bool,
                             axes: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)) -> Solid {
        var out = Solid(kind: .wall), index: [SIMD3<Int32>: UInt32] = [:]
        func vertex(_ v: SIMD3<Int32>) -> UInt32 {
            if let i = index[v] { return i }
            let i = UInt32(out.positions.count)
            out.positions.append(point(Int(v.x), Int(v.y), Int(v.z))); index[v] = i
            return i
        }
        for u in 0..<count.0 {
            for h in 0..<count.1 {
                for d in 0..<count.2 where solid(u, h, d) {
                    let cell = SIMD3<Int32>(Int32(u), Int32(h), Int32(d))
                    for (axis, direction) in [axes.0, axes.1, axes.2].enumerated() {
                        for side: Int32 in [0, 1] {
                            var next = cell
                            next[axis] += side * 2 - 1
                            guard !solid(Int(next.x), Int(next.y), Int(next.z)) else { continue }
                            var base = cell
                            base[axis] += side
                            var p = base, q = base, r = base
                            p[(axis + 1) % 3] += 1; q[(axis + 1) % 3] += 1; q[(axis + 2) % 3] += 1; r[(axis + 2) % 3] += 1
                            var quad = [base, p, q, r].map(vertex)
                            let a = out.positions[Int(quad[0])], b = out.positions[Int(quad[1])], c = out.positions[Int(quad[2])]
                            if simd_dot(simd_cross(b - a, c - a), direction * Float(side * 2 - 1)) < 0 { quad.reverse() }
                            out.indices += [quad[0], quad[1], quad[2], quad[0], quad[2], quad[3]]
                        }
                    }
                }
            }
        }
        return out
    }

    /// Függőleges hasáb egy (akár konkáv) sokszög fölött.
    private static func prism(_ kind: Kind, _ outline: [Vec2], _ bottom: Double, _ top: Double) -> Solid {
        let p = Polygon.signedArea(outline) >= 0 ? outline : outline.reversed()
        let n = UInt32(p.count)
        var s = Solid(kind: kind)
        s.positions = [bottom, top].flatMap { y in p.map { SIMD3(Float($0.x), Float(y), Float($0.y)) } }
        // Az (x, z) síkban pozitív körüljárás felülről nézve az óramutató járásával egyező: alul kifelé, felül fordítva.
        for t in triangulate(p) {
            s.indices += t.map(UInt32.init)
            s.indices += t.reversed().map { UInt32($0) + n }
        }
        for i in 0..<n {
            let j = (i + 1) % n
            s.indices += [i, i + n, j + n, i, j + n, j]
        }
        return s
    }

    /// Fülvágás pozitív irányítású egyszerű sokszögre.
    static func triangulate(_ p: [Vec2]) -> [[Int]] {
        var rest = Array(p.indices), out: [[Int]] = []
        while rest.count > 3 {
            let n = rest.count
            func ear(_ i: Int, strict: Bool) -> Bool {
                let a = p[rest[(i + n - 1) % n]], b = p[rest[i]], c = p[rest[(i + 1) % n]]
                guard cross(b - a, c - b) > 1e-12 else { return false }
                return !strict || !rest.contains { k in
                    let q = p[k]
                    return q != a && q != b && q != c && cross(b - a, q - a) >= -1e-12 && cross(c - b, q - b) >= -1e-12 && cross(a - c, q - c) >= -1e-12
                }
            }
            // Hibás (önmetsző, elfajult) sokszögnél se akadjon el.
            let i = (0..<n).first { ear($0, strict: true) } ?? (0..<n).first { ear($0, strict: false) } ?? 0
            out.append([rest[(i + n - 1) % n], rest[i], rest[(i + 1) % n]])
            rest.remove(at: i)
        }
        if rest.count == 3 { out.append(rest) }
        return out
    }
}
