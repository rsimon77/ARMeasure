import Foundation

/// Egy szint rajzolható alakja: elhelyezett, tengelyhez forgatott szobák, falvastagságokkal.
public struct LevelLayout: Sendable {
    public struct Edge: Sendable {
        public var wallID: UUID, a: Vec2, b: Vec2
        public var thickness: Double
        /// A vastagság a szomszéd szobától mért érték (nem az alapértelmezés).
        public var thicknessMeasured = false
        public var isVirtual: Bool, isMeasured: Bool, grade: WallQuality.Grade?
        public var dir: Vec2 { normalized(b - a) }
        public var out: Vec2 { Vec2(dir.y, -dir.x) }
        public var length: Double { FloorPlanKit.length(b - a) }
        /// A fal rajzolt sávja; a sarkoknál a szomszéd fal vastagságával meghosszabbítva.
        public var quad: [Vec2] = []
    }
    public struct PlacedOpening: Sendable {
        public var opening: Opening, a: Vec2, b: Vec2, out: Vec2, thickness: Double
        /// Ugyanazt a nyílást a szomszéd szobából is láttuk.
        public var isDuplicate = false
        /// A falfülke rajzolt mélysége: a rajzolt falat sosem töri át.
        public var nicheDepth: Double { min(opening.depth ?? 0.15, thickness * 0.85) }
    }
    public struct PlacedRoom: Sendable {
        public var room: Room, corners: [Vec2], edges: [Edge], openings: [PlacedOpening]
        public var furniture: [(name: String, outline: [Vec2])], partitions: [(Vec2, Vec2)]
        public var label: Vec2
    }
    public var rooms: [PlacedRoom]
    public var bounds = Bounds2()
    public let defaultThickness: Double

    public init(rooms source: [Room], defaultThickness: Double = 0.1) {
        self.defaultThickness = defaultThickness
        var dirs = Vec2.zero
        for r in source {
            let a = (dominantAngle(r.corners) + r.placement.angle) * 4
            dirs += Vec2(cos(a), sin(a)) * r.perimeter
        }
        let global = Rigid2(angle: FloorPlanKit.length(dirs) < 1e-9 ? 0 : -atan2(dirs.y, dirs.x) / 4)

        rooms = source.map { r in
            let t = r.placement.then(global)
            let c = r.corners.map(t.apply), n = c.count
            let measured = Set(r.measurements.compactMap { m -> UUID? in if case .wall(let id) = m.target { id } else { nil } })
            let edges = (0..<n).map { i in
                Edge(wallID: r.walls[i].id, a: c[i], b: c[(i + 1) % n], thickness: defaultThickness,
                     isVirtual: r.walls[i].isVirtual, isMeasured: measured.contains(r.walls[i].id), grade: r.walls[i].quality?.grade)
            }
            let furniture = r.furniture.map { f -> (name: String, outline: [Vec2]) in
                let local = Rigid2(angle: f.angle, offset: f.center).then(t), h = f.size / 2
                return (f.name, [Vec2(-h.x, -h.y), Vec2(h.x, -h.y), Vec2(h.x, h.y), Vec2(-h.x, h.y)].map(local.apply))
            }
            return PlacedRoom(room: r, corners: c, edges: edges, openings: [], furniture: furniture,
                              partitions: r.partitions.map { (t.apply($0.a), t.apply($0.b)) }, label: Polygon.labelPoint(c))
        }
        // Falvastagság a szemközti szoba faláig mért résből.
        for i in rooms.indices {
            for e in rooms[i].edges.indices {
                let w = rooms[i].edges[e]
                for j in rooms.indices where j != i {
                    for o in rooms[j].edges where dot(o.dir, w.dir) < -0.985 && !o.isVirtual {
                        let gap = dot((o.a + o.b) / 2 - w.a, w.out)
                        let t0 = dot(o.b - w.a, w.dir), t1 = dot(o.a - w.a, w.dir)
                        guard gap > 0.03, gap < 0.6, min(w.length, t1) - max(0, t0) > 0.3 else { continue }
                        if !rooms[i].edges[e].thicknessMeasured || gap < rooms[i].edges[e].thickness {
                            rooms[i].edges[e].thickness = gap; rooms[i].edges[e].thicknessMeasured = true
                        }
                    }
                }
            }
        }
        var seen: [(center: Vec2, dir: Vec2, room: Int)] = []
        for i in rooms.indices {
            let es = rooms[i].edges, n = es.count
            for k in 0..<n {
                let w = es[k], prev = es[(k + n - 1) % n], next = es[(k + 1) % n]
                let e0 = cross(prev.dir, w.dir) > 0.3 && !prev.isVirtual ? prev.thickness : 0
                let e1 = cross(w.dir, next.dir) > 0.3 && !next.isVirtual ? next.thickness : 0
                let a = w.a - w.dir * e0, b = w.b + w.dir * e1
                rooms[i].edges[k].quad = [w.a, w.b, b + w.out * w.thickness, a + w.out * w.thickness]
                bounds.add(w.a)
                if !w.isVirtual { rooms[i].edges[k].quad.forEach { bounds.add($0) } }
            }
            for o in rooms[i].room.openings {
                guard let k = rooms[i].room.wallIndex(o.wallID) else { continue }
                let w = es[k], half = min(o.width, w.length) / 2
                let t = max(half, min(w.length - half, o.position * w.length)), c = w.a + w.dir * t
                // A fülke nem megy át a falon, ezért a szomszéd szobával sem párosítjuk.
                let niche = o.kind == .niche
                let dup = !niche && seen.contains {
                    $0.room != i && abs(cross($0.dir, w.dir)) < 0.17 && abs(dot($0.center - c, w.dir)) < 0.4 && abs(dot($0.center - c, w.out)) < 0.6
                }
                if !dup && !niche { seen.append((c, w.dir, i)) }
                rooms[i].openings.append(PlacedOpening(opening: o, a: c - w.dir * half, b: c + w.dir * half, out: w.out,
                                                       thickness: w.thickness, isDuplicate: dup))
            }
        }
    }

    public func room(at p: Vec2) -> UUID? { rooms.first { Polygon.contains($0.corners, p) }?.room.id }
    public func wall(at p: Vec2, tolerance: Double) -> (room: UUID, wall: UUID)? {
        var best: (UUID, UUID)?, d = tolerance
        for r in rooms {
            for e in r.edges {
                let x = Polygon.distance(p, toSegment: e.a, e.b) + (Polygon.contains(r.corners, p) ? 0 : 0.01)
                if x < d { d = x; best = (r.room.id, e.wallID) }
            }
        }
        return best.map { (room: $0.0, wall: $0.1) }
    }
}
