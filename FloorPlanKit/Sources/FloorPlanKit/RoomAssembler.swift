import Foundation

/// A RoomPlan-tól független nyers bemenet, hogy telefon nélkül is tesztelhető legyen.
public struct RawSurface: Sendable {
    public var id: UUID, parentID: UUID?
    public var center: Vec3
    /// A felület vízszintes tengelye (világkoordinátában).
    public var axis: Vec3
    public var width: Double, height: Double
    public init(id: UUID = UUID(), parentID: UUID? = nil, center: Vec3, axis: Vec3, width: Double, height: Double) {
        self.id = id; self.parentID = parentID; self.center = center; self.axis = axis; self.width = width; self.height = height
    }
    var mid: Vec2 { Vec2(center.x, center.z) }
    var dir: Vec2 { normalized(Vec2(axis.x, axis.z)) }
    var ends: (Vec2, Vec2) { (mid - dir * (width / 2), mid + dir * (width / 2)) }
}

public struct RawRoom: Sendable {
    public var walls: [RawSurface] = [], doors: [RawSurface] = [], windows: [RawSurface] = [], openings: [RawSurface] = []
    public var floor: [Vec2] = []
    public var furniture: [Furniture] = []
    public var hasCurvedWalls = false
    public init() {}
}

public enum AssemblyError: LocalizedError {
    case noOutline
    public var errorDescription: String? { "Nem sikerült zárt alaprajzot összeállítani. Járd körbe újra a szobát, és minden sarkot mutass meg." }
}

public enum RoomAssembler {
    static let joinTolerance = 0.25

    /// Visszaadja a szobát és a padló világbeli magasságát.
    public static func assemble(_ raw: RawRoom, name: String) throws -> (room: Room, floorY: Double) {
        let walls = raw.walls.filter { $0.width > 0.05 }
        let floorPoly = simplify(raw.floor)
        let floorArea = Polygon.area(floorPoly)
        var outline: (corners: [Vec2], walls: [Wall])?
        var used = Set<UUID>()

        if !raw.hasCurvedWalls, let c = chain(walls), !Polygon.selfIntersects(c.corners), Polygon.area(c.corners) > 0.3,
           floorArea < 0.3 || abs(Polygon.area(c.corners) - floorArea) / floorArea < 0.2 {
            outline = c
        } else if floorArea > 0.3 {
            outline = fromFloor(floorPoly, walls)
        }
        guard var o = outline else { throw AssemblyError.noOutline }
        if Polygon.signedArea(o.corners) < 0 {
            let n = o.corners.count
            o = (o.corners.reversed(), (0..<n).map { o.walls[(2 * n - 2 - $0) % n] })
        }
        used.formUnion(o.walls.map(\.id))

        let base = walls.map { $0.center.y - $0.height / 2 }.sorted()
        let floorY = base.isEmpty ? 0 : base[base.count / 2]
        let height = median(walls.map(\.height)) ?? 2.6
        var room = Room(name: name, corners: o.corners, walls: o.walls, height: height)
        room.furniture = raw.furniture
        // Nyitott átjárónál a RoomPlan falat is adhat; ami nem része a kontúrnak, de a szobán belül van, válaszfal.
        room.partitions = walls.filter { w in
            guard !used.contains(w.id), Polygon.contains(o.corners, w.mid) else { return false }
            return distanceToOutline(w.mid, o.corners) > 0.2
        }.map { Partition(a: $0.ends.0, b: $0.ends.1) }

        for (kind, list) in [(Opening.Kind.door, raw.doors), (.window, raw.windows), (.opening, raw.openings)] {
            for s in list {
                guard let i = hostWall(s, room) else { continue }
                let a = room.corners[i], b = room.corners[(i + 1) % room.corners.count]
                let l = length(b - a)
                guard l > 0.1 else { continue }
                let t = dot(s.mid - a, (b - a) / l) / l
                room.openings.append(Opening(kind: kind, wallID: room.walls[i].id, position: min(1, max(0, t)),
                                             width: min(s.width, l), height: s.height,
                                             sill: max(0, s.center.y - s.height / 2 - floorY)))
            }
        }
        return (room, floorY)
    }

    static func chain(_ walls: [RawSurface]) -> (corners: [Vec2], walls: [Wall])? {
        guard walls.count >= 3, let start = walls.indices.max(by: { walls[$0].width < walls[$1].width }) else { return nil }
        struct Seg { var a: Vec2, b: Vec2, wall: Wall }
        var free = Set(walls.indices); free.remove(start)
        var segs = [Seg(a: walls[start].ends.0, b: walls[start].ends.1, wall: Wall(id: walls[start].id))]
        while true {
            let end = segs.last!.b
            var best: (i: Int, d: Double, flip: Bool)?
            for i in free {
                let (p, q) = walls[i].ends
                for (d, flip) in [(length(p - end), false), (length(q - end), true)] where d < (best?.d ?? .infinity) { best = (i, d, flip) }
            }
            let home = length(segs[0].a - end)
            guard let b = best, !(segs.count >= 3 && home <= b.d + 1e-6), b.d < 3 else { break }
            free.remove(b.i)
            let (p, q) = walls[b.i].ends
            let next = Seg(a: b.flip ? q : p, b: b.flip ? p : q, wall: Wall(id: walls[b.i].id))
            if b.d > joinTolerance { segs.append(Seg(a: end, b: next.a, wall: Wall(isVirtual: true))) }
            segs.append(next)
        }
        guard segs.count >= 3 else { return nil }
        if length(segs[0].a - segs.last!.b) > joinTolerance {
            segs.append(Seg(a: segs.last!.b, b: segs[0].a, wall: Wall(isVirtual: true)))
        }
        // Sarok i = az (i-1). és az i. szakasz találkozása.
        let corners = segs.indices.map { i -> Vec2 in
            let prev = segs[(i + segs.count - 1) % segs.count], cur = segs[i]
            let mid = (prev.b + cur.a) / 2
            if prev.wall.isVirtual { return cur.a }
            if cur.wall.isVirtual { return prev.b }
            if let x = intersect(prev.a, prev.b - prev.a, cur.a, cur.b - cur.a), length(x - mid) < 2 * joinTolerance { return x }
            return mid
        }
        return (corners, segs.map(\.wall))
    }

    static func fromFloor(_ poly: [Vec2], _ walls: [RawSurface]) -> (corners: [Vec2], walls: [Wall]) {
        var free = walls
        let out = poly.indices.map { i -> Wall in
            let a = poly[i], b = poly[(i + 1) % poly.count], u = normalized(b - a), m = (a + b) / 2
            let hit = free.indices.filter {
                abs(cross(u, free[$0].dir)) < 0.17 && abs(cross(u, free[$0].mid - m)) < 0.2
                    && abs(dot(free[$0].mid - m, u)) < (free[$0].width + length(b - a)) / 2
            }.min { length(free[$0].mid - m) < length(free[$1].mid - m) }
            guard let h = hit else { return Wall(isVirtual: true) }
            return Wall(id: free.remove(at: h).id)
        }
        return (poly, out)
    }

    /// Kiveszi az ismétlődő és az egyenesbe eső pontokat.
    static func simplify(_ p: [Vec2]) -> [Vec2] {
        var r = p
        var changed = true
        while changed, r.count > 3 {
            changed = false
            for i in r.indices {
                let a = r[(i + r.count - 1) % r.count], b = r[i], c = r[(i + 1) % r.count]
                if length(b - a) < 0.02 || abs(cross(normalized(b - a), normalized(c - b))) < 0.02 && dot(b - a, c - b) > 0 {
                    r.remove(at: i); changed = true; break
                }
            }
        }
        return r.count >= 3 ? r : []
    }

    private static func distanceToOutline(_ p: Vec2, _ c: [Vec2]) -> Double {
        c.indices.map { Polygon.distance(p, toSegment: c[$0], c[($0 + 1) % c.count]) }.min() ?? .infinity
    }

    private static func hostWall(_ s: RawSurface, _ room: Room) -> Int? {
        if let p = s.parentID, let i = room.wallIndex(p) { return i }
        let n = room.corners.count
        let c = (0..<n).filter { abs(cross(normalized(room.corners[($0 + 1) % n] - room.corners[$0]), s.dir)) < 0.35 }
            .map { ($0, Polygon.distance(s.mid, toSegment: room.corners[$0], room.corners[($0 + 1) % n])) }
            .min { $0.1 < $1.1 }
        guard let c, c.1 < 0.4 else { return nil }
        return c.0
    }
}

func median(_ v: [Double]) -> Double? {
    guard !v.isEmpty else { return nil }
    let s = v.sorted(), m = s.count / 2
    return s.count % 2 == 1 ? s[m] : (s[m - 1] + s[m]) / 2
}
