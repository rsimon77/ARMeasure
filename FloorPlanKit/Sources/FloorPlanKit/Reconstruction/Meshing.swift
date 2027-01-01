import Foundation
import simd

/// Marching cubes esettáblák, a lapok szakaszaiból felépítve (így a szomszédos kockák biztosan illeszkednek).
private enum Cube {
    static let edges: [(Int, Int)] = (0..<8).flatMap { a in [1, 2, 4].compactMap { a & $0 == 0 ? (a, a | $0) : nil } }
    static let triangles: [[Int]] = build()

    private static func edge(_ a: Int, _ b: Int) -> Int { edges.firstIndex { $0 == (min(a, b), max(a, b)) }! }
    private static func build() -> [[Int]] {
        var faces: [[Int]] = []
        for axis in 0..<3 {
            let u = 1 << ((axis + 1) % 3), v = 1 << ((axis + 2) % 3)
            faces.append([0, v, u | v, u])
            faces.append([0, u, u | v, v].map { $0 | 1 << axis })
        }
        var table = (0..<256).map { config -> [Int] in
            var next = [Int: Int]()
            for f in faces {
                for k in 0..<4 where config >> f[k] & 1 == 0 && config >> f[(k + 1) % 4] & 1 == 1 {
                    for j in 1..<4 {
                        let a = f[(k + j) % 4], b = f[(k + j + 1) % 4]
                        if config >> a & 1 == 1 && config >> b & 1 == 0 {
                            next[edge(f[k], f[(k + 1) % 4])] = edge(a, b)
                            break
                        }
                    }
                }
            }
            var out: [Int] = []
            while let start = next.keys.min() {
                var loop = [start], e = next.removeValue(forKey: start)!
                while e != start { loop.append(e); e = next.removeValue(forKey: e)! }
                for i in 1..<loop.count - 1 { out += [loop[0], loop[i], loop[i + 1]] }
            }
            return out
        }
        // A normális a szabad tér (pozitív oldal) felé mutasson: a 0. sarok esetén (1,1,1) irányba.
        func middle(_ e: Int) -> SIMD3<Float> {
            func corner(_ c: Int) -> SIMD3<Float> { SIMD3(Float(c & 1), Float(c >> 1 & 1), Float(c >> 2 & 1)) }
            return (corner(edges[e].0) + corner(edges[e].1)) / 2
        }
        let t = table[1].map(middle)
        if simd_dot(simd_cross(t[1] - t[0], t[2] - t[0]), SIMD3(1, 1, 1)) < 0 {
            table = table.map { l in stride(from: 0, to: l.count, by: 3).flatMap { [l[$0], l[$0 + 2], l[$0 + 1]] } }
        }
        return table
    }
}

extension Volume {
    /// A nulla szintfelület kinyerése közös csúcsokkal.
    func mesh(minWeight: Float) throws -> TriangleMesh {
        var mesh = TriangleMesh()
        var shared: [Int: UInt32] = [:]
        shared.reserveCapacity(blocks.count * 48)
        let table = Cube.triangles
        var values = [Float](repeating: 0, count: 729)

        func gradient(_ i: SIMD3<Int32>, _ own: Float) -> SIMD3<Float> {
            var g = SIMD3<Float>()
            for a in 0..<3 {
                var step = SIMD3<Int32>(); step[a] = 1
                let p = at(i &+ step), m = at(i &- step)
                if let p, let m { g[a] = (p.x - m.x) / 2 } else if let p { g[a] = p.x - own } else if let m { g[a] = own - m.x }
            }
            return g
        }

        for n in 0..<blocks.count {
            if n & 255 == 0 { try checkCancel() }
            let origin = coords[n] &* 8
            var around = [UnsafeMutablePointer<Voxel>?](repeating: nil, count: 8)
            for k in 0..<8 { around[k] = block(coords[n] &+ SIMD3(Int32(k & 1), Int32(k >> 1 & 1), Int32(k >> 2))) }
            var low = false, high = false
            for z in 0...8 {
                for y in 0...8 {
                    for x in 0...8 {
                        var v = Float.nan
                        if let b = around[x >> 3 | (y >> 3) << 1 | (z >> 3) << 2] {
                            let q = b[(x & 7) | (y & 7) << 3 | (z & 7) << 6]
                            if q.y >= minWeight { v = q.x; if v < 0 { low = true } else { high = true } }
                        }
                        values[x + 9 * y + 81 * z] = v
                    }
                }
            }
            if !(low && high) { continue }
            for z in 0..<8 {
                for y in 0..<8 {
                    for x in 0..<8 {
                        var config = 0, valid = true
                        for c in 0..<8 {
                            let v = values[x + (c & 1) + 9 * (y + (c >> 1 & 1)) + 81 * (z + (c >> 2))]
                            if v.isNaN { valid = false; break }
                            if v < 0 { config |= 1 << c }
                        }
                        if !valid || config == 0 || config == 255 { continue }
                        var ids: [UInt32] = []
                        for e in table[config] {
                            let (a, b) = Cube.edges[e]
                            let pa = SIMD3<Int32>(Int32(x + (a & 1)), Int32(y + (a >> 1 & 1)), Int32(z + (a >> 2)))
                            let pb = SIMD3<Int32>(Int32(x + (b & 1)), Int32(y + (b >> 1 & 1)), Int32(z + (b >> 2)))
                            let ia = origin &+ pa
                            let key = Volume.key(ia) << 2 | (b - a) >> 1
                            if let id = shared[key] { ids.append(id); continue }
                            let va = values[Int(pa.x + 9 * pa.y + 81 * pa.z)], vb = values[Int(pb.x + 9 * pb.y + 81 * pb.z)]
                            let t = min(max(va / (va - vb), 0.001), 0.999)
                            let fa = SIMD3<Float>(ia), fb = SIMD3<Float>(origin &+ pb)
                            let ga = gradient(ia, va), gb = gradient(origin &+ pb, vb)
                            let g = ga + (gb - ga) * t
                            let id = UInt32(mesh.positions.count)
                            mesh.positions.append((fa + (fb - fa) * t) * voxel)
                            mesh.normals.append(simd_length_squared(g) > 1e-12 ? simd_normalize(g) : SIMD3(0, 1, 0))
                            shared[key] = id
                            ids.append(id)
                        }
                        mesh.indices += ids
                    }
                }
            }
        }
        return mesh
    }
}

/// Élek szerinti szomszédság: háromszögenként három szomszéd (−1: nincs vagy nem sokaság-él).
func triangleNeighbors(_ indices: [UInt32]) -> [Int32] {
    var edges = [(UInt64, Int32)]()
    edges.reserveCapacity(indices.count)
    for i in 0..<indices.count {
        let a = UInt64(indices[i]), b = UInt64(indices[i - i % 3 + (i + 1) % 3])
        edges.append((min(a, b) << 32 | max(a, b), Int32(i)))
    }
    edges.sort { $0.0 < $1.0 }
    var out = [Int32](repeating: -1, count: indices.count)
    var i = 0
    while i < edges.count {
        var j = i + 1
        while j < edges.count && edges[j].0 == edges[i].0 { j += 1 }
        if j - i == 2 {
            out[Int(edges[i].1)] = edges[i + 1].1 / 3
            out[Int(edges[i + 1].1)] = edges[i].1 / 3
        }
        i = j
    }
    return out
}

extension TriangleMesh {
    /// Kis lebegő darabok törlése és az apró lyukak befoltozása.
    mutating func clean(minArea: Float) {
        var parent = Array(0..<Int32(positions.count))
        func root(_ i: Int32) -> Int32 {
            var i = i
            while parent[Int(i)] != i { parent[Int(i)] = parent[Int(parent[Int(i)])]; i = parent[Int(i)] }
            return i
        }
        for t in stride(from: 0, to: indices.count, by: 3) {
            let a = root(Int32(indices[t]))
            for k in 1...2 { parent[Int(root(Int32(indices[t + k])))] = a }
        }
        var area = [Float](repeating: 0, count: positions.count)
        for t in stride(from: 0, to: indices.count, by: 3) {
            let p = positions[Int(indices[t])]
            area[Int(root(Int32(indices[t])))] += simd_length(simd_cross(positions[Int(indices[t + 1])] - p, positions[Int(indices[t + 2])] - p)) / 2
        }
        var kept: [UInt32] = []
        kept.reserveCapacity(indices.count)
        for t in stride(from: 0, to: indices.count, by: 3) where area[Int(root(Int32(indices[t])))] >= minArea {
            kept += indices[t..<t + 3]
        }
        indices = kept
        fillHoles(maxEdges: 16)
    }

    private mutating func fillHoles(maxEdges: Int) {
        let neighbors = triangleNeighbors(indices)
        var next: [UInt32: UInt32] = [:]
        for i in 0..<indices.count where neighbors[i] < 0 { next[indices[i - i % 3 + (i + 1) % 3]] = indices[i] }
        var visited = Set<UInt32>()
        for start in next.keys.sorted() where !visited.contains(start) {
            var loop = [start], v = next[start]
            visited.insert(start)
            while let n = v, n != start, !visited.contains(n), loop.count <= maxEdges { loop.append(n); visited.insert(n); v = next[n] }
            guard v == start, loop.count >= 3, loop.count <= maxEdges else { continue }
            let center = loop.reduce(SIMD3<Float>()) { $0 + positions[Int($1)] } / Float(loop.count)
            let normal = loop.reduce(SIMD3<Float>()) { $0 + normals[Int($1)] }
            let id = UInt32(positions.count)
            positions.append(center)
            normals.append(simd_length_squared(normal) > 0 ? simd_normalize(normal) : SIMD3(0, 1, 0))
            for i in 0..<loop.count { indices += [loop[i], loop[(i + 1) % loop.count], id] }
        }
    }

    /// Enyhe, zsugorodásmentes (Taubin) simítás a mérési zaj ellen.
    mutating func smooth(iterations: Int) {
        for i in 0..<iterations * 2 {
            var sum = [SIMD3<Float>](repeating: .zero, count: positions.count)
            var count = [Float](repeating: 0, count: positions.count)
            for t in stride(from: 0, to: indices.count, by: 3) {
                for k in 0..<3 {
                    let a = Int(indices[t + k]), b = Int(indices[t + (k + 1) % 3])
                    sum[a] += positions[b]; count[a] += 1
                    sum[b] += positions[a]; count[b] += 1
                }
            }
            let f: Float = i % 2 == 0 ? 0.5 : -0.52
            for v in positions.indices where count[v] > 0 { positions[v] += (sum[v] / count[v] - positions[v]) * f }
        }
    }
}
