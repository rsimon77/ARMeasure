import Foundation
import simd

/// Hibakvadrika (szimmetrikus 4×4).
private struct Quadric {
    var a = SIMD4<Double>(), b = SIMD4<Double>(), c = SIMD2<Double>() // xx xy xz xw | yy yz yw zz | zw ww
    init() {}
    init(_ n: SIMD3<Double>, _ d: Double) {
        a = SIMD4(n.x * n.x, n.x * n.y, n.x * n.z, n.x * d)
        b = SIMD4(n.y * n.y, n.y * n.z, n.y * d, n.z * n.z)
        c = SIMD2(n.z * d, d * d)
    }
    static func + (l: Quadric, r: Quadric) -> Quadric { var q = l; q.a += r.a; q.b += r.b; q.c += r.c; return q }
    func error(_ p: SIMD3<Double>) -> Double {
        p.x * (a.x * p.x + 2 * (a.y * p.y + a.z * p.z + a.w)) + p.y * (b.x * p.y + 2 * (b.y * p.z + b.z)) + p.z * (b.w * p.z + 2 * c.x) + c.y
    }
    var optimum: SIMD3<Double>? {
        let m = simd_double3x3(SIMD3(a.x, a.y, a.z), SIMD3(a.y, b.x, b.y), SIMD3(a.z, b.y, b.w))
        return abs(m.determinant) > 1e-3 ? m.inverse * SIMD3(-a.w, -b.z, -c.x) : nil
    }
}

extension TriangleMesh {
    /// Kvadrikus élösszevonás: a sík részek ritkulnak, az élek megmaradnak.
    mutating func decimate(target: Int, flatError: Double, maxEdge: Float) throws {
        var tris = stride(from: 0, to: indices.count, by: 3).map { SIMD3<UInt32>(indices[$0], indices[$0 + 1], indices[$0 + 2]) }
        var alive = [Bool](repeating: true, count: tris.count)
        var count = tris.count
        var quadrics = [Quadric](repeating: Quadric(), count: positions.count)
        var faces = [[Int32]](repeating: [], count: positions.count)
        var border = [Bool](repeating: false, count: positions.count)
        for (i, n) in triangleNeighbors(indices).enumerated() where n < 0 {
            border[Int(indices[i])] = true
            border[Int(indices[i - i % 3 + (i + 1) % 3])] = true
        }
        func normal(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> SIMD3<Float> { simd_cross(b - a, c - a) }
        for (t, tri) in tris.enumerated() {
            let p = positions[Int(tri.x)]
            let n = SIMD3<Double>(normal(p, positions[Int(tri.y)], positions[Int(tri.z)]))
            let l = simd_length(n)
            for k in 0..<3 { faces[Int(tri[k])].append(Int32(t)) }
            if l < 1e-12 { continue }
            let u = n / l
            let q = Quadric(u, -simd_dot(u, SIMD3<Double>(p)))
            for k in 0..<3 { quadrics[Int(tri[k])] = quadrics[Int(tri[k])] + q }
        }
        var dirty = [Int32](repeating: -1, count: tris.count)
        var threshold = flatError / 27
        var pass: Int32 = 0
        var ringA: [UInt32] = [], ringB: [UInt32] = []
        while pass < 16 && (threshold <= flatError * 1.01 || count > target) {
            try checkCancel()
            var removed = 0
            for t in 0..<tris.count where alive[t] && dirty[t] != pass {
                for k in 0..<3 {
                    let v0 = Int(tris[t][k]), v1 = Int(tris[t][(k + 1) % 3])
                    if border[v0] || border[v1] { continue }
                    let q = quadrics[v0] + quadrics[v1]
                    let p0 = SIMD3<Double>(positions[v0]), p1 = SIMD3<Double>(positions[v1]), mid = (p0 + p1) / 2
                    var best = mid, error = q.error(mid)
                    if let o = q.optimum, simd_distance(o, mid) < simd_distance(p0, p1) { best = o; error = q.error(o) }
                    else {
                        for p in [p0, p1] where q.error(p) < error { best = p; error = q.error(p) }
                    }
                    if error > threshold { continue }
                    let p = SIMD3<Float>(best)
                    // Fordulás, elfajulás és túl hosszú él kizárása.
                    var ok = true, shared = 0
                    ringA.removeAll(keepingCapacity: true); ringB.removeAll(keepingCapacity: true)
                    for (v, other) in [(v0, v1), (v1, v0)] {
                        for f in faces[v] where ok {
                            let tri = tris[Int(f)]
                            var j = 0
                            while Int(tri[j]) != v { j += 1 }
                            let a = Int(tri[(j + 1) % 3]), b = Int(tri[(j + 2) % 3])
                            if v == v0 { ringA.append(UInt32(a)); ringA.append(UInt32(b)) } else { ringB.append(UInt32(a)); ringB.append(UInt32(b)) }
                            if a == other || b == other { if v == v0 { shared += 1 }; continue }
                            let pa = positions[a], pb = positions[b]
                            let old = normal(positions[v], pa, pb), new = normal(p, pa, pb)
                            if simd_dot(old, new) <= 0.6 * simd_length(old) * simd_length(new) || simd_length(new) < 1e-9 { ok = false }
                            if simd_distance(p, pa) > maxEdge || simd_distance(p, pb) > maxEdge { ok = false }
                        }
                    }
                    if !ok || shared != 2 { continue }
                    // Sokaság-feltétel: a két csúcsnak pontosan a két szemközti a közös szomszédja.
                    let common = Set(ringA).intersection(ringB).subtracting([UInt32(v0), UInt32(v1)])
                    if common.count != 2 { continue }
                    let n = normals[v0] + normals[v1]
                    if simd_length_squared(n) > 1e-8 { normals[v0] = simd_normalize(n) }
                    positions[v0] = p
                    quadrics[v0] = q
                    var merged: [Int32] = []
                    for f in faces[v0] + faces[v1] {
                        let i = Int(f)
                        if !alive[i] { continue }
                        var tri = tris[i]
                        for j in 0..<3 where Int(tri[j]) == v1 { tri[j] = UInt32(v0) }
                        if tri.x == tri.y || tri.y == tri.z || tri.x == tri.z {
                            alive[i] = false
                            count -= 1
                            removed += 1
                            for j in 0..<3 {
                                let o = Int(tris[i][j])
                                if o != v0 && o != v1 { faces[o].removeAll { $0 == f } }
                            }
                        } else {
                            tris[i] = tri
                            dirty[i] = pass
                            merged.append(f)
                        }
                    }
                    faces[v0] = merged.filter { alive[Int($0)] }
                    faces[v1] = []
                    break
                }
            }
            pass += 1
            threshold *= removed > count / 50 && threshold >= flatError ? 2 : 3
        }
        // Tömörítés.
        var map = [Int32](repeating: -1, count: positions.count)
        var p: [SIMD3<Float>] = [], n: [SIMD3<Float>] = [], out: [UInt32] = []
        out.reserveCapacity(count * 3)
        for (t, tri) in tris.enumerated() where alive[t] {
            for k in 0..<3 {
                let v = Int(tri[k])
                if map[v] < 0 { map[v] = Int32(p.count); p.append(positions[v]); n.append(normals[v]) }
                out.append(UInt32(map[v]))
            }
        }
        positions = p; normals = n; indices = out
    }
}
