import Foundation

public struct MeasurementCheck: Sendable, Hashable {
    public var id: UUID
    /// Kiegyenlített mínusz mért hossz, méterben.
    public var residual: Double
    /// Mért mínusz szkennelt hossz, méterben.
    public var deviation: Double
    public var isSuspicious: Bool
}

/// Súlyozott legkisebb négyzetes kiegyenlítés: a szkennelt alakot a mérésekhez igazítja.
public enum Adjustment {
    @discardableResult
    public static func apply(to room: inout Room) -> [MeasurementCheck] {
        let s = room.scannedCorners, n = s.count
        guard n >= 3 else { return [] }
        let axis = dominantAngle(s)
        struct Edge { var i: Int, j: Int, u: Vec2, len: Double, wAlong: Double, wAcross: Double }
        let edges = (0..<n).map { i -> Edge in
            let j = (i + 1) % n, d = s[j] - s[i], len = length(d)
            var ang = atan2(d.y, d.x), snapped = false
            if room.squared {
                let near = axis + ((ang - axis) / (.pi / 2)).rounded() * (.pi / 2)
                if abs(ang - near) < 2 * .pi / 180 { ang = near; snapped = true }
            }
            let along: Double = switch room.walls[i].quality?.grade { case .good: 0.012; case .medium: 0.02; default: 0.03 }
            let across = snapped ? 0.0003 : 0.002 + 0.002 * len
            return Edge(i: i, j: j, u: Vec2(cos(ang), sin(ang)), len: len, wAlong: 1 / (along * along), wAcross: 1 / (across * across))
        }
        let obs = room.measurements.compactMap { m -> (m: Measurement, i: Int, j: Int)? in
            guard m.value > 0, let (i, j) = endpoints(m, room) else { return nil }
            return (m, i, j)
        }
        var p = s
        for _ in 0..<25 {
            var A = [[Double]](repeating: [Double](repeating: 0, count: 2 * n), count: 2 * n)
            var g = [Double](repeating: 0, count: 2 * n)
            // Egy (p_j - p_i)·dir = target alakú egyenlet hozzáadása.
            func add(_ i: Int, _ j: Int, _ dir: Vec2, _ r: Double, _ w: Double) {
                let idx = [2 * i, 2 * i + 1, 2 * j, 2 * j + 1], c = [-dir.x, -dir.y, dir.x, dir.y]
                for a in 0..<4 { g[idx[a]] -= w * c[a] * r; for b in 0..<4 { A[idx[a]][idx[b]] += w * c[a] * c[b] } }
            }
            for e in edges {
                let d = p[e.j] - p[e.i], v = Vec2(-e.u.y, e.u.x)
                add(e.i, e.j, e.u, dot(d, e.u) - e.len, e.wAlong)
                add(e.i, e.j, v, dot(d, v), e.wAcross)
            }
            for o in obs {
                let d = p[o.j] - p[o.i]
                add(o.i, o.j, normalized(d), length(d) - o.m.value, 1 / (o.m.source.sigma * o.m.source.sigma))
            }
            for k in 0..<n {
                let d = p[k] - s[k]
                A[2 * k][2 * k] += 1; A[2 * k + 1][2 * k + 1] += 1
                g[2 * k] -= d.x; g[2 * k + 1] -= d.y
            }
            guard let x = solve(A, g) else { break }
            for k in 0..<n { p[k] += Vec2(x[2 * k], x[2 * k + 1]) }
            if x.allSatisfy({ abs($0) < 1e-7 }) { break }
        }
        let valid = p.allSatisfy { $0.x.isFinite && $0.y.isFinite } && !Polygon.selfIntersects(p) && Polygon.signedArea(p) * Polygon.signedArea(s) > 0
        room.corners = valid ? p : s
        let c = room.corners
        return obs.map { o in
            let res = length(c[o.j] - c[o.i]) - o.m.value
            let scan = length(s[o.j] - s[o.i]), dev = o.m.value - scan
            return MeasurementCheck(id: o.m.id, residual: res, deviation: dev,
                                    isSuspicious: !valid || abs(res) > 3 * o.m.source.sigma || abs(dev) > max(0.08, 0.03 * scan))
        }
    }

    static func endpoints(_ m: Measurement, _ room: Room) -> (Int, Int)? {
        let n = room.scannedCorners.count
        switch m.target {
        case .wall(let id):
            guard let i = room.wallIndex(id) else { return nil }
            return (i, (i + 1) % n)
        case .diagonal(let i, let j):
            guard i != j, (0..<n).contains(i), (0..<n).contains(j) else { return nil }
            return (i, j)
        }
    }

    static func solve(_ m: [[Double]], _ b: [Double]) -> [Double]? {
        var a = m, x = b
        let n = b.count
        for c in 0..<n {
            let p = (c..<n).max { abs(a[$0][c]) < abs(a[$1][c]) }!
            guard abs(a[p][c]) > 1e-12 else { return nil }
            a.swapAt(c, p); x.swapAt(c, p)
            for r in (c + 1)..<n where a[r][c] != 0 {
                let f = a[r][c] / a[c][c]
                for k in c..<n { a[r][k] -= f * a[c][k] }
                x[r] -= f * x[c]
            }
        }
        for c in stride(from: n - 1, through: 0, by: -1) {
            for k in (c + 1)..<max(n, c + 1) { x[c] -= a[c][k] * x[k] }
            x[c] /= a[c][c]
        }
        return x
    }
}

/// A falak hosszal súlyozott főiránya (−45°…45°).
public func dominantAngle(_ c: [Vec2]) -> Double {
    var v = Vec2.zero
    for i in c.indices {
        let d = c[(i + 1) % c.count] - c[i], a = atan2(d.y, d.x) * 4
        v += Vec2(cos(a), sin(a)) * length(d)
    }
    return length(v) < 1e-9 ? 0 : atan2(v.y, v.x) / 4
}

/// Méretarány-kalibráció ismert távolságokból.
public struct Calibration: Codable, Hashable, Sendable {
    public struct Pair: Codable, Identifiable, Hashable, Sendable {
        public var id = UUID()
        /// Az app nyers (korrekció nélküli) mérése, méterben.
        public var raw: Double
        public var reference: Double
        public init(raw: Double, reference: Double) { self.raw = raw; self.reference = reference }
        public var isUsable: Bool { raw >= 1 && reference >= 1 && abs(reference / raw - 1) <= 0.03 }
    }
    public var pairs: [Pair] = []
    public init(pairs: [Pair] = []) { self.pairs = pairs }
    public var scale: Double {
        let u = pairs.filter(\.isUsable)
        guard !u.isEmpty else { return 1 }
        return u.reduce(0) { $0 + $1.raw * $1.reference } / u.reduce(0) { $0 + $1.raw * $1.raw }
    }
}
