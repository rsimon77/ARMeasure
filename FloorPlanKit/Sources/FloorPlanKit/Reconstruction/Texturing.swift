import CoreGraphics
import Foundation
import simd

struct TextureView {
    let camera: CameraView
    let projector: Projector
    let url: URL
    let depth: DepthFrame
}

private struct Candidate { var score: Float, view: Int32 }
private let perTriangle = 6
private let pageSize = 4096
private let padding = 4

private struct Chart {
    var view = -1
    var triangles: [Int32] = []
    var vertices: [UInt32] = []
    var origin = SIMD2<Float>(), size = SIMD2<Float>()
    var page = 0, x = 0, y = 0, w = 0, h = 0
}

extension Reconstruction {
    static func texture(_ mesh: TriangleMesh, views input: [TextureView], pages maxPages: Int,
                        progress: @Sendable (Double, String) -> Void, lap: (String) -> Void) throws -> TexturedMesh {
        let cores = max(2, ProcessInfo.processInfo.activeProcessorCount)
        // 1. Kicsinyített képek és élesség.
        var views: [TextureView] = [], thumbs: [Bitmap] = [], sharpness: [Float] = []
        for start in stride(from: 0, to: input.count, by: cores) {
            try checkCancel()
            progress(0.5 + 0.08 * Double(start) / Double(input.count), "Képek előkészítése")
            let batch = Array(input[start..<min(start + cores, input.count)])
            let out = Buffer<(Bitmap, Float)?>(batch.count, nil)
            parallel(batch.count) { i in
                guard let image = Bitmap.load(batch[i].url),
                      let mid = Bitmap(image: image, width: 640, height: max(1, 640 * image.height / image.width)),
                      let small = Bitmap(image: image, width: 320, height: max(1, 320 * image.height / image.width)) else { return }
                out[i] = (small, sharp(mid))
            }
            for i in batch.indices {
                guard let (small, s) = out[i] else { continue }
                views.append(batch[i]); thumbs.append(small); sharpness.append(s)
            }
        }
        guard !views.isEmpty else { throw ReconstructionError(message: "Egyetlen színes kép sem olvasható be.") }
        let median = sharpness.sorted()[sharpness.count / 2]
        sharpness = sharpness.map { min(1.3, max(0.3, $0 / max(median, 1e-3))) }
        lap("képek előkészítése")

        // 2. Nézetek pontozása takarásvizsgálattal.
        let triangles = mesh.indices.count / 3, vertexCount = mesh.positions.count
        var candidates = [Candidate](repeating: Candidate(score: 0, view: -1), count: triangles * perTriangle)
        for start in stride(from: 0, to: views.count, by: cores) {
            try checkCancel()
            progress(0.58 + 0.12 * Double(start) / Double(views.count), "Legjobb nézetek keresése")
            let n = min(cores, views.count - start)
            let out = Buffer<[(Int32, Float)]>(n, [])
            parallel(n) { i in out[i] = score(mesh, views[start + i], sharpness[start + i]) }
            for i in 0..<n {
                for (t, s) in out[i] {
                    let base = Int(t) * perTriangle
                    if s <= candidates[base + perTriangle - 1].score { continue }
                    var k = perTriangle - 1
                    while k > 0 && candidates[base + k - 1].score < s { candidates[base + k] = candidates[base + k - 1]; k -= 1 }
                    candidates[base + k] = Candidate(score: s, view: Int32(start + i))
                }
            }
        }
        lap("nézetválasztás")

        // 3. Címkék simítása, hogy a szomszédos háromszögek közös nézetből kapjanak képet.
        let neighbors = triangleNeighbors(mesh.indices)
        var label = (0..<triangles).map { candidates[$0 * perTriangle].view }
        for _ in 0..<8 {
            try checkCancel()
            var changed = 0
            for t in 0..<triangles {
                let base = t * perTriangle, best = candidates[base].score
                if best <= 0 { continue }
                var choice = label[t], cost = Float.infinity
                for k in 0..<perTriangle {
                    let c = candidates[base + k]
                    if c.view < 0 || c.score < 0.25 * best { break }
                    var e = 1 - c.score / best
                    for j in 0..<3 {
                        let n = Int(neighbors[t * 3 + j])
                        if n >= 0 && label[n] != c.view { e += 0.3 }
                    }
                    if e < cost { cost = e; choice = c.view }
                }
                if choice != label[t] { label[t] = choice; changed += 1 }
            }
            if changed < triangles / 500 { break }
        }

        // 4. Expozíció- és fehéregyensúly-kiegyenlítés az átfedésekből.
        progress(0.71, "Fényerő kiegyenlítése")
        let gains = solveGains(mesh, views, thumbs, candidates)

        // 5. Foltok: azonos nézetű, összefüggő háromszögek (legfeljebb ~512 képpontos csempékre vágva).
        var tile = [Int](repeating: -1, count: triangles)
        for t in 0..<triangles where label[t] >= 0 {
            let p = views[Int(label[t])].projector
            let c = (mesh.positions[Int(mesh.indices[3 * t])] + mesh.positions[Int(mesh.indices[3 * t + 1])] + mesh.positions[Int(mesh.indices[3 * t + 2])]) / 3
            let q = p.pixel(p.camera(c))
            tile[t] = Int(label[t]) << 16 | Int(max(0, q.x) / 512) << 8 | Int(max(0, q.y) / 512)
        }
        var charts: [Chart] = [], unseen: [Int32] = []
        var done = [Bool](repeating: false, count: triangles)
        var stamp = [Int32](repeating: -1, count: vertexCount)
        for seed in 0..<triangles where !done[seed] {
            done[seed] = true
            if label[seed] < 0 { unseen.append(Int32(seed)); continue }
            var chart = Chart()
            chart.view = Int(label[seed])
            chart.triangles = [Int32(seed)]
            var head = 0
            while head < chart.triangles.count {
                let t = Int(chart.triangles[head]); head += 1
                for j in 0..<3 {
                    let n = Int(neighbors[t * 3 + j])
                    if n >= 0 && !done[n] && tile[n] == tile[seed] { done[n] = true; chart.triangles.append(Int32(n)) }
                }
            }
            let p = views[chart.view].projector
            var lo = SIMD2<Float>(repeating: .infinity), hi = -lo
            for t in chart.triangles {
                for k in 0..<3 {
                    let v = mesh.indices[Int(t) * 3 + k]
                    if stamp[Int(v)] == Int32(charts.count) { continue }
                    stamp[Int(v)] = Int32(charts.count)
                    chart.vertices.append(v)
                    let q = p.pixel(p.camera(mesh.positions[Int(v)]))
                    lo = simd_min(lo, q); hi = simd_max(hi, q)
                }
            }
            chart.origin = lo; chart.size = hi - lo
            charts.append(chart)
        }

        // 6. Varratok kiegyenlítése: csúcsonkénti színkorrekció foltonként.
        var sum = [SIMD4<Float>](repeating: .zero, count: vertexCount)
        var colors: [[SIMD3<Float>]] = charts.map { chart in
            let p = views[chart.view].projector, image = thumbs[chart.view], k = Float(image.width) / Float(p.width)
            return chart.vertices.map { v in
                let q = p.pixel(p.camera(mesh.positions[Int(v)])) * k
                let c = simd_min(image.sample(q.x, q.y) * gains[chart.view], SIMD3(repeating: 255))
                sum[Int(v)] += SIMD4(c, 1)
                return c
            }
        }
        var vertexColor = sum.map { $0.w > 0 ? SIMD3($0.x, $0.y, $0.z) / $0.w : SIMD3<Float>(-1, -1, -1) }
        let corrections = Buffer<[SIMD3<Float>]>(charts.count, [])
        parallelRange(charts.count) { range in
            for c in range {
                corrections[c] = level(mesh, charts[c], colors[c], vertexColor, sum)
            }
        }
        colors = []
        spread(&vertexColor, mesh.indices)

        // 7. Elhelyezés az atlaszoldalakon.
        try checkCancel()
        progress(0.74, "Textúraatlasz összeállítása")
        let cellSide = 4, blockCells = 128
        var colorBlocks: [Chart] = stride(from: 0, to: unseen.count, by: blockCells * 16).map { start in
            var c = Chart()
            c.triangles = Array(unseen[start..<min(start + blockCells * 16, unseen.count)])
            c.w = blockCells * cellSide
            c.h = (c.triangles.count + blockCells - 1) / blockCells * cellSide
            return c
        }
        let area = charts.reduce(0.0) { $0 + Double(($1.size.x + 8) * ($1.size.y + 8)) }
        var scale = Float(min(1, (Double(maxPages) * Double(pageSize * pageSize) * 0.9 / max(area, 1)).squareRoot()))
        var all = charts + colorBlocks
        colorBlocks = []
        var heights: [Int] = []
        while true {
            for i in 0..<charts.count {
                all[i].w = min(pageSize, Int((all[i].size.x * scale).rounded(.up)) + 2 * padding)
                all[i].h = min(pageSize, Int((all[i].size.y * scale).rounded(.up)) + 2 * padding)
            }
            heights = pack(&all)
            if heights.count <= maxPages || scale < 0.05 { break }
            scale *= 0.92
        }

        // 8. Képpontok átmásolása.
        var bitmaps = heights.map { Bitmap(width: pageSize, height: max(4, ($0 + 3) / 4 * 4)) }
        var byView = [[Int]](repeating: [], count: views.count)
        for i in 0..<charts.count { byView[all[i].view].append(i) }
        let used = byView.indices.filter { !byView[$0].isEmpty }
        let step = min(cores, 6)
        for start in stride(from: 0, to: used.count, by: step) {
            try checkCancel()
            progress(0.75 + 0.2 * Double(start) / Double(used.count), "Textúra másolása")
            parallel(min(step, used.count - start)) { n in
                let v = used[start + n]
                let cam = views[v].camera
                guard let image = Bitmap.load(views[v].url), let source = Bitmap(image: image, width: cam.width, height: cam.height) else { return }
                for i in byView[v] {
                    copy(mesh, all[i], corrections[i], views[v].projector, source, gains[v], scale, bitmaps[all[i].page])
                }
            }
        }

        // 9. Háló összeállítása; a nem látott háromszögek 4×4-es színmintát kapnak.
        var out = TexturedMesh()
        out.pageIndices = Array(repeating: [], count: bitmaps.count)
        var local = [UInt32](repeating: 0, count: vertexCount)
        for (i, chart) in all.enumerated() {
            let bitmap = bitmaps[chart.page]
            let dims = SIMD2<Float>(Float(bitmap.width), Float(bitmap.height))
            if i < charts.count {
                let p = views[chart.view].projector
                for v in chart.vertices {
                    local[Int(v)] = UInt32(out.positions.count)
                    let q = (p.pixel(p.camera(mesh.positions[Int(v)])) - chart.origin) * scale
                    out.positions.append(mesh.positions[Int(v)])
                    out.normals.append(mesh.normals[Int(v)])
                    out.uvs.append(simd_clamp((q + SIMD2(Float(chart.x + padding), Float(chart.y + padding))) / dims, .zero, .one))
                }
                for t in chart.triangles {
                    for k in 0..<3 { out.pageIndices[chart.page].append(local[Int(mesh.indices[Int(t) * 3 + k])]) }
                }
            } else {
                for (n, t) in chart.triangles.enumerated() {
                    let x = chart.x + (n % blockCells) * cellSide, y = chart.y + n / blockCells * cellSide
                    let c = (0..<3).map { k -> SIMD3<Float> in
                        let v = vertexColor[Int(mesh.indices[Int(t) * 3 + k])]
                        return v.x < 0 ? SIMD3(150, 148, 144) : v
                    }
                    for py in 0..<cellSide {
                        for px in 0..<cellSide {
                            var a = max(0, Float(px) / 3), b = max(0, Float(py) / 3)
                            if a + b > 1 { let s = a + b; a /= s; b /= s }
                            let color = c[0] * (1 - a - b) + c[1] * a + c[2] * b
                            let q = bitmap.pixels.p + ((y + py) * bitmap.width + x + px) * 4
                            for k in 0..<3 { q[k] = UInt8(max(0, min(255, color[k]))) }
                        }
                    }
                    for k in 0..<3 {
                        let v = Int(mesh.indices[Int(t) * 3 + k])
                        out.pageIndices[chart.page].append(UInt32(out.positions.count))
                        out.positions.append(mesh.positions[v])
                        out.normals.append(mesh.normals[v])
                        out.uvs.append((SIMD2(Float(x), Float(y)) + SIMD2(k == 1 ? 3.5 : 0.5, k == 2 ? 3.5 : 0.5)) / dims)
                    }
                }
            }
        }
        lap("textúrázás")
        progress(0.96, "Textúrák tömörítése")
        while !bitmaps.isEmpty {
            try checkCancel()
            try autoreleasepool {
                guard let data = bitmaps.removeFirst().jpeg(quality: 0.85) else {
                    throw ReconstructionError(message: "Nem sikerült a textúrát tömöríteni (kevés a memória?).")
                }
                out.pages.append(data)
            }
        }
        lap("JPEG")
        return out
    }
}

/// Élesség: a fényesség második deriváltjának átlaga.
private func sharp(_ b: Bitmap) -> Float {
    let p = b.pixels.p, w = b.width
    var sum = 0
    for y in 1..<max(1, b.height - 1) {
        for x in 1..<w - 1 {
            let i = (y * w + x) * 4 + 1
            sum += abs(4 * Int(p[i]) - Int(p[i - 4]) - Int(p[i + 4]) - Int(p[i - 4 * w]) - Int(p[i + 4 * w]))
        }
    }
    return Float(sum) / Float(b.width * b.height)
}

/// Egy nézetben látható háromszögek pontszáma; a takarást a háló mélységképe dönti el.
private func score(_ mesh: TriangleMesh, _ view: TextureView, _ sharpness: Float) -> [(Int32, Float)] {
    let p = view.projector
    let w = 480, h = max(1, 480 * p.height / p.width)
    let k = Float(w) / Float(p.width)
    let count = mesh.positions.count
    var projected = [SIMD3<Float>](repeating: .zero, count: count) // képpont x, y, mélység
    for i in 0..<count {
        let c = p.camera(mesh.positions[i])
        if c.z > 0.1 { let q = p.pixel(c); projected[i] = SIMD3(q.x, q.y, c.z) }
    }
    var zbuffer = [Float](repeating: .infinity, count: w * h)
    zbuffer.withUnsafeMutableBufferPointer { z in
        for t in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = projected[Int(mesh.indices[t])], b = projected[Int(mesh.indices[t + 1])], c = projected[Int(mesh.indices[t + 2])]
            if a.z == 0 || b.z == 0 || c.z == 0 { continue }
            let ax = a.x * k, ay = a.y * k, bx = b.x * k, by = b.y * k, cx = c.x * k, cy = c.y * k
            let x0 = max(0, Int((min(ax, bx, cx) - 0.5).rounded(.up))), x1 = min(w - 1, Int((max(ax, bx, cx) - 0.5).rounded(.down)))
            let y0 = max(0, Int((min(ay, by, cy) - 0.5).rounded(.up))), y1 = min(h - 1, Int((max(ay, by, cy) - 0.5).rounded(.down)))
            if x0 > x1 || y0 > y1 { continue }
            let area = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)
            if abs(area) < 1e-6 { continue }
            let ia = 1 / a.z, ib = 1 / b.z, ic = 1 / c.z
            for y in y0...y1 {
                for x in x0...x1 {
                    let px = Float(x) + 0.5, py = Float(y) + 0.5
                    let u = ((bx - px) * (cy - py) - (by - py) * (cx - px)) / area
                    let v = ((cx - px) * (ay - py) - (cy - py) * (ax - px)) / area
                    if u < -0.001 || v < -0.001 || u + v > 1.001 { continue }
                    let d = 1 / (u * ia + v * ib + (1 - u - v) * ic)
                    if d < z[y * w + x] { z[y * w + x] = d }
                }
            }
        }
    }
    let margin: Float = 6
    let limit = SIMD2(Float(p.width) - margin, Float(p.height) - margin)
    // Csúcsonként: 0 = nem látszik, 1 = látszik, 0,3 = közeli takaró széle mellett.
    var visible = [Float](repeating: 0, count: count)
    for i in 0..<count {
        let q = projected[i]
        if q.z == 0 || q.x < margin || q.y < margin || q.x > limit.x || q.y > limit.y { continue }
        let x = min(w - 1, Int(q.x * k)), y = min(h - 1, Int(q.y * k))
        if q.z > zbuffer[y * w + x] + 0.02 + 0.012 * q.z { continue }
        var quality: Float = 1
        for (dx, dy) in [(-4, 0), (4, 0), (0, -4), (0, 4)] where zbuffer[min(h - 1, max(0, y + dy)) * w + min(w - 1, max(0, x + dx))] < q.z - 0.15 { quality = 0.3 }
        visible[i] = quality
    }
    var out: [(Int32, Float)] = []
    let depth = view.depth, dk = Float(depth.width) / Float(p.width)
    for t in 0..<mesh.indices.count / 3 {
        let i0 = Int(mesh.indices[3 * t]), i1 = Int(mesh.indices[3 * t + 1]), i2 = Int(mesh.indices[3 * t + 2])
        let quality = min(visible[i0], visible[i1], visible[i2])
        if quality == 0 { continue }
        let a = projected[i0], b = projected[i1], c = projected[i2]
        let p0 = mesh.positions[i0], e1 = mesh.positions[i1] - p0, e2 = mesh.positions[i2] - p0
        let n = simd_cross(e1, e2)
        let toEye = p.center - p0 - (e1 + e2) / 3
        let cosine = simd_dot(n, toEye) / max(1e-12, simd_length(n) * simd_length(toEye))
        if cosine < 0.15 { continue }
        let area = abs((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)) / 2
        if area <= 0 { continue }
        let m = (a + b + c) / 3
        // A LiDAR szerint közelebbi, a hálóból kimaradt takaró.
        let lidar = depth.depth[min(depth.height - 1, Int(m.y * dk)) * depth.width + min(depth.width - 1, Int(m.x * dk))]
        if lidar > 0 && lidar < m.z - 0.12 - 0.03 * m.z { continue }
        let edge = min(m.x, m.y, Float(p.width) - m.x, Float(p.height) - m.y) / (0.1 * Float(p.height))
        out.append((Int32(t), area * cosine * sharpness * quality * (0.5 + 0.5 * min(1, edge))))
    }
    return out
}

/// Nézetenkénti csatornaerősítés: a közös pontok színei egyezzenek (logaritmusos legkisebb négyzetek).
private func solveGains(_ mesh: TriangleMesh, _ views: [TextureView], _ thumbs: [Bitmap], _ candidates: [Candidate]) -> [SIMD3<Float>] {
    let triangles = mesh.indices.count / 3
    var observations: [(view: Int, point: Int, color: SIMD3<Float>)] = []
    var points = 0
    for t in stride(from: 0, to: triangles, by: max(1, triangles / 20_000)) {
        let c = (mesh.positions[Int(mesh.indices[3 * t])] + mesh.positions[Int(mesh.indices[3 * t + 1])] + mesh.positions[Int(mesh.indices[3 * t + 2])]) / 3
        var seen = false
        for k in 0..<perTriangle {
            let v = Int(candidates[t * perTriangle + k].view)
            if v < 0 { break }
            let p = views[v].projector, image = thumbs[v]
            let q = p.pixel(p.camera(c)) * (Float(image.width) / Float(p.width))
            let color = image.sample(q.x, q.y)
            if color.min() < 12 || color.max() > 243 { continue }
            observations.append((v, points, SIMD3(log(color.x), log(color.y), log(color.z))))
            seen = true
        }
        if seen { points += 1 }
    }
    var gain = [SIMD3<Float>](repeating: .zero, count: views.count)
    for _ in 0..<40 {
        var mean = [SIMD4<Float>](repeating: .zero, count: points)
        for o in observations { mean[o.point] += SIMD4(o.color + gain[o.view], 1) }
        var next = [SIMD4<Float>](repeating: .zero, count: views.count)
        for o in observations {
            let m = mean[o.point]
            if m.w < 2 { continue }
            let d = SIMD3(m.x, m.y, m.z) / m.w - o.color
            // Robusztus súly: a tükröződés, elmozdulás kevésbé számít.
            let w = 1 / (1 + 25 * simd_length_squared(d - gain[o.view]))
            next[o.view] += SIMD4(d * w, w)
        }
        for v in gain.indices where next[v].w > 0 { gain[v] = SIMD3(next[v].x, next[v].y, next[v].z) / (next[v].w + 0.3) }
    }
    let average = gain.reduce(SIMD3<Float>.zero, +) / Float(gain.count)
    return gain.map { g in
        let d = simd_clamp(g - average, SIMD3(repeating: -0.5), SIMD3(repeating: 0.5))
        return SIMD3(exp(d.x), exp(d.y), exp(d.z))
    }
}

/// A folthatár csúcsain a közös átlaghoz húzunk, a korrekció a folt belseje felé elhal.
private func level(_ mesh: TriangleMesh, _ chart: Chart, _ own: [SIMD3<Float>], _ mean: [SIMD3<Float>], _ sum: [SIMD4<Float>]) -> [SIMD3<Float>] {
    var index = [UInt32: Int](minimumCapacity: chart.vertices.count)
    for (i, v) in chart.vertices.enumerated() { index[v] = i }
    let limit = SIMD3<Float>(repeating: 28)
    var value = [SIMD3<Float>](repeating: .zero, count: own.count)
    var seam = [Bool](repeating: false, count: own.count)
    for (i, v) in chart.vertices.enumerated() where sum[Int(v)].w > 1 {
        seam[i] = true
        value[i] = simd_clamp(mean[Int(v)] - own[i], -limit, limit)
    }
    var edges: [(Int, Int)] = []
    edges.reserveCapacity(chart.triangles.count * 3)
    for t in chart.triangles {
        let ids = (0..<3).map { index[mesh.indices[Int(t) * 3 + $0]]! }
        for k in 0..<3 { edges.append((ids[k], ids[(k + 1) % 3])) }
    }
    for pass in 0..<14 {
        var acc = [SIMD4<Float>](repeating: .zero, count: own.count)
        for (a, b) in edges {
            if !seam[b] || seam[a] { acc[b] += SIMD4(value[a], 1) }
            if !seam[a] || seam[b] { acc[a] += SIMD4(value[b], 1) }
        }
        for i in value.indices where acc[i].w > 0 {
            let average = SIMD3(acc[i].x, acc[i].y, acc[i].z) / acc[i].w
            // A varraton enyhe simítás (a mintavételi zaj ellen), belül csillapodó terjesztés.
            if seam[i] { if pass < 3 { value[i] = (value[i] + average) / 2 } } else { value[i] = average * 0.93 }
        }
    }
    return value
}

/// A nem látott csúcsok a szomszédoktól kapnak színt.
private func spread(_ color: inout [SIMD3<Float>], _ indices: [UInt32]) {
    for _ in 0..<200 {
        var changed = false
        var next = color
        for t in stride(from: 0, to: indices.count, by: 3) {
            for k in 0..<3 {
                let a = Int(indices[t + k]), b = Int(indices[t + (k + 1) % 3])
                if color[a].x < 0 && color[b].x >= 0 { next[a] = color[b]; changed = true }
                if color[b].x < 0 && color[a].x >= 0 { next[b] = color[a]; changed = true }
            }
        }
        color = next
        if !changed { break }
    }
}

/// Polcos csomagolás magasság szerint; visszaadja az oldalak felhasznált magasságát.
private func pack(_ charts: inout [Chart]) -> [Int] {
    let order = charts.indices.sorted { (charts[$0].h, charts[$0].w, $1) > (charts[$1].h, charts[$1].w, $0) }
    var shelves: [(page: Int, y: Int, height: Int, x: Int)] = []
    var heights: [Int] = []
    var open = 0 // az ennél korábbi polcok gyakorlatilag tele vannak
    for i in order {
        let w = charts[i].w, h = charts[i].h
        while open < shelves.count && pageSize - shelves[open].x < 12 { open += 1 }
        var s = shelves.indices[open...].first { pageSize - shelves[$0].x >= w && shelves[$0].height >= h }
        if s == nil {
            let page = heights.indices.first { pageSize - heights[$0] >= h } ?? heights.count
            if page == heights.count { heights.append(0) }
            shelves.append((page, heights[page], h, 0))
            heights[page] += h
            s = shelves.count - 1
        }
        charts[i].page = shelves[s!].page
        charts[i].x = shelves[s!].x
        charts[i].y = shelves[s!].y
        shelves[s!].x += w
    }
    return heights
}

/// Egy folt téglalapjának kitöltése a forrásképből (erősítéssel és varratkorrekcióval).
private func copy(_ mesh: TriangleMesh, _ chart: Chart, _ correction: [SIMD3<Float>], _ projector: Projector,
                  _ source: Bitmap, _ gain: SIMD3<Float>, _ scale: Float, _ target: Bitmap) {
    // A korrekció durva rácson (8 atlaszpixel), a háromszögekből interpolálva.
    let cell: Float = 8
    let gw = chart.w / 8 + 2, gh = chart.h / 8 + 2
    var grid = [SIMD4<Float>](repeating: .zero, count: gw * gh)
    var index = [UInt32: Int](minimumCapacity: chart.vertices.count)
    var position: [SIMD2<Float>] = []
    for (i, v) in chart.vertices.enumerated() {
        index[v] = i
        position.append(((projector.pixel(projector.camera(mesh.positions[Int(v)])) - chart.origin) * scale + SIMD2(repeating: Float(padding))) / cell)
    }
    for t in chart.triangles {
        let i = (0..<3).map { index[mesh.indices[Int(t) * 3 + $0]]! }
        let a = position[i[0]], b = position[i[1]], c = position[i[2]]
        let area = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        if abs(area) < 1e-6 { continue }
        let lo = simd_max(SIMD2<Float>(repeating: 0), simd_min(a, simd_min(b, c)).rounded(.down))
        let hi = simd_min(SIMD2(Float(gw - 1), Float(gh - 1)), simd_max(a, simd_max(b, c)).rounded(.up))
        if lo.x > hi.x || lo.y > hi.y { continue }
        for y in Int(lo.y)...Int(hi.y) {
            for x in Int(lo.x)...Int(hi.x) {
                let px = Float(x), py = Float(y)
                var u = ((b.x - px) * (c.y - py) - (b.y - py) * (c.x - px)) / area
                var v = ((c.x - px) * (a.y - py) - (c.y - py) * (a.x - px)) / area
                var w = 1 - u - v
                // A háromszög melletti rácspontok is kapnak (kisebb súlyú) értéket.
                let outside = min(u, v, w)
                if outside < -0.7 { continue }
                u = max(0, u); v = max(0, v); w = max(0, w)
                let s = u + v + w
                let value = (correction[i[0]] * u + correction[i[1]] * v + correction[i[2]] * w) / s
                let weight: Float = outside >= -0.001 ? 1 : 0.01
                grid[y * gw + x] += SIMD4(value * weight, weight)
            }
        }
    }
    var field = grid.map { $0.w > 0 ? SIMD3($0.x, $0.y, $0.z) / $0.w : SIMD3<Float>(repeating: .nan) }
    for _ in 0..<4 {
        var next = field
        for y in 0..<gh {
            for x in 0..<gw where field[y * gw + x].x.isNaN {
                var sum = SIMD3<Float>(), n: Float = 0
                for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] where x + dx >= 0 && x + dx < gw && y + dy >= 0 && y + dy < gh {
                    let v = field[(y + dy) * gw + x + dx]
                    if !v.x.isNaN { sum += v; n += 1 }
                }
                if n > 0 { next[y * gw + x] = sum / n }
            }
        }
        field = next
    }
    field = field.map { $0.x.isNaN ? .zero : $0 }
    let inverse = 1 / scale
    for y in 0..<chart.h {
        let fy = (Float(y) + 0.5) / cell, iy = min(gh - 2, Int(fy)), ty = fy - Float(iy)
        let sy = chart.origin.y + (Float(y - padding) + 0.5) * inverse
        var q = target.pixels.p + ((chart.y + y) * target.width + chart.x) * 4
        for x in 0..<chart.w {
            let fx = (Float(x) + 0.5) / cell, ix = min(gw - 2, Int(fx)), tx = fx - Float(ix)
            let top = field[iy * gw + ix] + (field[iy * gw + ix + 1] - field[iy * gw + ix]) * tx
            let bottom = field[(iy + 1) * gw + ix] + (field[(iy + 1) * gw + ix + 1] - field[(iy + 1) * gw + ix]) * tx
            let sx = chart.origin.x + (Float(x - padding) + 0.5) * inverse
            let color = simd_clamp(source.sample(sx, sy) * gain + top + (bottom - top) * ty + SIMD3(repeating: 0.5), .zero, SIMD3(repeating: 255))
            q[0] = UInt8(color.x); q[1] = UInt8(color.y); q[2] = UInt8(color.z)
            q += 4
        }
    }
}
