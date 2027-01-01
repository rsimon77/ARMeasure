import FloorPlanKit
import simd

/// A bejárás tiszta geometriája: padló, falak (ajtónyílásokkal), ütközés.
struct WalkGeometry {
    struct Segment { var a: SIMD2<Float>, b: SIMD2<Float> }
    static let radius: Float = 0.2
    let polygon: [SIMD2<Float>]
    let walls: [Segment]

    /// `scanned`: a fényképekből épült hálóhoz a szkennelt, az alaprajzi modellhez a javított sarkok kellenek.
    init(_ room: Room, scanned: Bool = true) {
        func p(_ v: Vec2) -> SIMD2<Float> { SIMD2(Float(v.x), Float(v.y)) }
        let corners = scanned && room.scannedCorners.count == room.walls.count ? room.scannedCorners : room.corners
        polygon = corners.map(p)
        var out: [Segment] = []
        for (i, wall) in room.walls.enumerated() where i < corners.count {
            let a = p(corners[i]), b = p(corners[(i + 1) % corners.count]), len = simd_distance(a, b)
            guard len > 0.01 else { continue }
            var parts: [(Float, Float)] = [(0, len)]
            for o in room.openings where o.wallID == wall.id && (o.kind == .door || o.kind == .opening) && o.sill < 0.3 {
                // Keskeny nyíláson is át lehessen férni.
                let mid = Float(o.position) * len, half = max(Float(o.width) / 2, Self.radius + 0.12)
                parts = parts.flatMap { s, e in [(s, min(e, mid - half)), (max(s, mid + half), e)].filter { $0.1 - $0.0 > 0.01 } }
            }
            let d = (b - a) / len
            out += parts.map { Segment(a: a + d * $0.0, b: a + d * $0.1) }
        }
        out += room.partitions.map { Segment(a: p($0.a), b: p($0.b)) }
        walls = out
    }

    /// Lépés csúszással a falak mentén; kis részlépésekben, hogy ne lehessen átugrani a falat.
    func move(_ from: SIMD2<Float>, by delta: SIMD2<Float>) -> SIMD2<Float> {
        let steps = max(1, Int((simd_length(delta) / 0.05).rounded(.up)))
        var p = from
        for _ in 0..<steps {
            p += delta / Float(steps)
            for _ in 0..<3 {
                for w in walls {
                    let ab = w.b - w.a
                    let q = w.a + ab * max(0, min(1, simd_dot(p - w.a, ab) / simd_length_squared(ab)))
                    let d = simd_distance(p, q)
                    if d < Self.radius, d > 1e-5 { p = q + (p - q) / d * Self.radius }
                }
            }
        }
        return p
    }

    /// Az első fal távolsága egy irányban.
    func ray(_ from: SIMD2<Float>, _ dir: SIMD2<Float>) -> Float {
        var best = Float(50)
        for w in walls {
            let e = w.b - w.a, det = dir.x * e.y - dir.y * e.x
            guard abs(det) > 1e-6 else { continue }
            let r = w.a - from
            let t = (r.x * e.y - r.y * e.x) / det, s = (r.x * dir.y - r.y * dir.x) / det
            if t > 0, s >= 0, s <= 1 { best = min(best, t) }
        }
        return best
    }

    func contains(_ p: SIMD2<Float>) -> Bool {
        var inside = false
        for i in polygon.indices {
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
        }
        return inside
    }

    var center: SIMD2<Float> { polygon.isEmpty ? .zero : (low + high) / 2 }
    var low: SIMD2<Float> { polygon.reduce(polygon.first ?? .zero) { simd_min($0, $1) } }
    var high: SIMD2<Float> { polygon.reduce(polygon.first ?? .zero) { simd_max($0, $1) } }

    /// Kezdőállás: a leghosszabb rálátás iránya, a háttal lévő falhoz közel.
    func start() -> (position: SIMD2<Float>, direction: SIMD2<Float>) {
        var inside = center
        if !contains(inside) || walls.contains(where: { distance(inside, $0) < 0.4 }) {
            var best: Float = -1
            for i in 1..<20 {
                for j in 1..<20 {
                    let p = low + (high - low) * SIMD2(Float(i), Float(j)) / 20
                    guard contains(p) else { continue }
                    let d = walls.map { distance(p, $0) }.min() ?? 0
                    if d > best { best = d; inside = p }
                }
            }
        }
        var dir = SIMD2<Float>(0, -1)
        var longest: Float = 0
        for i in 0..<72 {
            let a = Float(i) / 72 * 2 * .pi, d = SIMD2(cos(a), sin(a))
            let l = ray(inside, d) + min(ray(inside, -d), 3)
            if l > longest { longest = l; dir = d }
        }
        let back = max(0, ray(inside, -dir) - 0.45)
        return (move(inside, by: -dir * back), dir)
    }

    private func distance(_ p: SIMD2<Float>, _ w: Segment) -> Float {
        let ab = w.b - w.a
        return simd_distance(p, w.a + ab * max(0, min(1, simd_dot(p - w.a, ab) / simd_length_squared(ab))))
    }

    /// A padló magassága: a vízszintes csúcsok magasság-hisztogramjának legalsó erős csúcsa.
    static func floor(_ positions: [SIMD3<Float>], normals: [SIMD3<Float>]) -> Float {
        var bins: [Int: Int] = [:]
        let flat = normals.count == positions.count
        for i in stride(from: 0, to: positions.count, by: 3) where !flat || abs(normals[i].y) > 0.85 {
            bins[Int((positions[i].y / 0.04).rounded(.down)), default: 0] += 1
        }
        guard let top = bins.values.max(), let low = bins.filter({ $0.value > top / 4 }).keys.min() else {
            return positions.lazy.map(\.y).min() ?? 0
        }
        return (Float(low) + 0.5) * 0.04
    }
}
