import Foundation
import simd

/// Ritka, 8³-os blokkokból álló TSDF rács. Egy voxel: (előjeles távolság a csonkoláshoz mérve, súly).
final class Volume {
    typealias Voxel = SIMD2<Float>
    let voxel: Float, truncation: Float
    static let maxBlocks = 110_000
    private(set) var coords: [SIMD3<Int32>] = []
    private(set) var blocks: [UnsafeMutablePointer<Voxel>] = []
    private var map: [Int: Int] = [:]
    private var lastKey = Int.min
    private var lastBlock: UnsafeMutablePointer<Voxel>?

    init(voxel: Float, truncation: Float) { self.voxel = voxel; self.truncation = truncation }
    deinit { for b in blocks { b.deallocate() } }

    static func key(_ c: SIMD3<Int32>) -> Int { (Int(c.x) + 0x80000) | (Int(c.y) + 0x80000) << 20 | (Int(c.z) + 0x80000) << 40 }

    func block(_ c: SIMD3<Int32>) -> UnsafeMutablePointer<Voxel>? {
        let k = Volume.key(c)
        if k != lastKey { lastKey = k; lastBlock = map[k].map { blocks[$0] } }
        return lastBlock
    }
    private func allocate(_ c: SIMD3<Int32>) -> Int? {
        let k = Volume.key(c)
        if let i = map[k] { return i }
        guard blocks.count < Volume.maxBlocks else { return nil }
        let p = UnsafeMutablePointer<Voxel>.allocate(capacity: 512)
        p.initialize(repeating: Voxel(1, 0), count: 512)
        map[k] = blocks.count
        blocks.append(p); coords.append(c)
        lastKey = Int.min
        return blocks.count - 1
    }
    /// Voxel a globális rácsindex alapján.
    @inline(__always) func at(_ i: SIMD3<Int32>) -> Voxel? {
        guard let b = block(i &>> 3) else { return nil }
        let l = i & 7
        let v = b[Int(l.x | l.y << 3 | l.z << 6)]
        return v.y > 0 ? v : nil
    }
    /// Trilineáris érték és gradiens (voxel-egységben) egy világbeli pontban.
    func sample(_ p: SIMD3<Float>) -> (value: Float, gradient: SIMD3<Float>)? {
        let q = p / voxel, f = q.rounded(.down), t = q - f
        let i = SIMD3<Int32>(f)
        var c = [Float](repeating: 0, count: 8)
        for k in 0..<8 {
            guard let v = at(i &+ SIMD3(Int32(k & 1), Int32(k >> 1 & 1), Int32(k >> 2))) else { return nil }
            c[k] = v.x
        }
        func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
        let x00 = mix(c[0], c[1], t.x), x10 = mix(c[2], c[3], t.x), x01 = mix(c[4], c[5], t.x), x11 = mix(c[6], c[7], t.x)
        let y0 = mix(x00, x10, t.y), y1 = mix(x01, x11, t.y)
        let gx = mix(mix(c[1] - c[0], c[3] - c[2], t.y), mix(c[5] - c[4], c[7] - c[6], t.y), t.z)
        let gy = mix(x10 - x00, x11 - x01, t.z)
        return (mix(y0, y1, t.z), SIMD3(gx, gy, y1 - y0))
    }

    /// Egy mélységkép beolvasztása.
    func integrate(_ frame: DepthFrame, _ cam: Projector) {
        let w = frame.width, h = frame.height
        let size = voxel * 8
        var touched = Set<Int>()
        var previous = Int.min
        for y in stride(from: 0, to: h, by: 2) {
            for x in stride(from: 0, to: w, by: 2) {
                let d = frame.depth[y * w + x]
                if d == 0 { continue }
                let a = cam.world(Float(x) + 0.5, Float(y) + 0.5, d - truncation)
                let b = cam.world(Float(x) + 0.5, Float(y) + 0.5, d + truncation)
                let steps = max(1, Int((simd_distance(a, b) / (size * 0.5)).rounded(.up)))
                for s in 0...steps {
                    let c = SIMD3<Int32>(((a + (b - a) * (Float(s) / Float(steps))) / size).rounded(.down))
                    let k = Volume.key(c)
                    if k == previous { continue }
                    previous = k
                    if let i = allocate(c) { touched.insert(i) }
                }
            }
        }
        let list = Array(touched)
        frame.depth.withUnsafeBufferPointer { dp in
            frame.weight.withUnsafeBufferPointer { wp in
                parallelRange(list.count) { range in
                    for n in range { update(list[n], cam, dp, wp, w, h) }
                }
            }
        }
    }

    private func update(_ index: Int, _ cam: Projector, _ depth: UnsafeBufferPointer<Float>,
                        _ weight: UnsafeBufferPointer<Float>, _ w: Int, _ h: Int) {
        let data = blocks[index]
        let origin = SIMD3<Float>(coords[index] &* 8) * voxel
        let base = cam.camera(origin)
        let dx = SIMD3(cam.r0.x, cam.r1.x, cam.r2.x) * voxel
        let dy = SIMD3(cam.r0.y, cam.r1.y, cam.r2.y) * voxel
        let dz = SIMD3(cam.r0.z, cam.r1.z, cam.r2.z) * voxel
        for z in 0..<8 {
            for y in 0..<8 {
                var p = base + dy * Float(y) + dz * Float(z)
                for x in 0..<8 {
                    defer { p += dx }
                    if p.z < 0.1 { continue }
                    let u = cam.fx * p.x / p.z + cam.cx, v = cam.fy * p.y / p.z + cam.cy
                    if !(u >= 0 && v >= 0 && u < Float(w) && v < Float(h)) { continue }
                    let n = Int(v) * w + Int(u)
                    var d = depth[n]
                    if d == 0 { continue }
                    let wt = weight[n]
                    // Sima felületen bilineáris mélység, hogy ne lépcsőzzön.
                    let bu = u - 0.5, bv = v - 0.5
                    if bu >= 0, bv >= 0, bu < Float(w - 1), bv < Float(h - 1) {
                        let i = Int(bv) * w + Int(bu)
                        let a = depth[i], b = depth[i + 1], c = depth[i + w], e = depth[i + w + 1]
                        let lo = min(a, b, c, e)
                        if lo > 0, max(a, b, c, e) - lo < 0.04 * lo {
                            let tx = bu - bu.rounded(.down), ty = bv - bv.rounded(.down)
                            let top = a + (b - a) * tx, bottom = c + (e - c) * tx
                            d = top + (bottom - top) * ty
                        }
                    }
                    let sdf = d - p.z
                    if sdf < -truncation { continue }
                    let k = x | y << 3 | z << 6
                    let old = data[k]
                    let value = min(1, sdf / truncation)
                    let total = old.y + wt
                    data[k] = Voxel((old.x * old.y + value * wt) / total, min(total, 60))
                }
            }
        }
    }

    /// Kis, korlátozott pont–sík illesztés a már felépült felülethez: a világbeli korrekciót finomítja.
    func refine(_ frame: DepthFrame, _ view: CameraView, _ pose: simd_float4x4, correction: simd_float4x4) -> simd_float4x4 {
        var current = correction
        var points: [SIMD3<Float>] = []
        let flat = Projector(view, transform: matrix_identity_float4x4)
        for y in stride(from: 2, to: frame.height, by: 4) {
            for x in stride(from: 2, to: frame.width, by: 4) {
                let d = frame.depth[y * frame.width + x]
                if d > 0 {
                    let p = flat.world(Float(x) + 0.5, Float(y) + 0.5, d)
                    let w = pose * SIMD4(p, 1)
                    points.append(SIMD3(w.x, w.y, w.z))
                }
            }
        }
        for _ in 0..<4 {
            var a = simd_float3x3(), b = simd_float3x3(), c = simd_float3x3()
            var g0 = SIMD3<Float>(), g1 = SIMD3<Float>()
            var count = 0
            let cp = current * SIMD4(pose[3].x, pose[3].y, pose[3].z, 1)
            let center = SIMD3(cp.x, cp.y, cp.z)
            for q in points {
                let w4 = current * SIMD4(q, 1)
                let p = SIMD3(w4.x, w4.y, w4.z)
                guard let s = sample(p), abs(s.value) < 0.8, simd_length_squared(s.gradient) > 1e-6 else { continue }
                let n = simd_normalize(s.gradient)
                let r = s.value * truncation
                let weight = min(1, 0.006 / max(abs(r), 1e-6))
                let m = simd_cross(p - center, n)
                a += simd_float3x3(m * (m.x * weight), m * (m.y * weight), m * (m.z * weight))
                b += simd_float3x3(m * (n.x * weight), m * (n.y * weight), m * (n.z * weight))
                c += simd_float3x3(n * (n.x * weight), n * (n.y * weight), n * (n.z * weight))
                g0 -= m * (r * weight); g1 -= n * (r * weight)
                count += 1
            }
            if count < 300 { return correction }
            // Csillapítás: a rosszul meghatározott irányokban nem mozdulunk.
            let damping = Float(count) * 0.015
            var h = [[Float]](repeating: [Float](repeating: 0, count: 7), count: 6)
            for i in 0..<3 {
                for j in 0..<3 {
                    h[i][j] = a[j][i]; h[i][j + 3] = b[j][i]; h[j + 3][i] = b[j][i]; h[i + 3][j + 3] = c[j][i]
                }
                h[i][6] = g0[i]; h[i + 3][6] = g1[i]
            }
            // Gauss–Jordan; a mátrix a csillapítás miatt pozitív definit.
            for i in 0..<6 {
                h[i][i] += damping
                for r in stride(from: i + 1, to: 6, by: 1) {
                    let f = h[r][i] / h[i][i]
                    for k in i..<7 { h[r][k] -= f * h[i][k] }
                }
            }
            var x = [Float](repeating: 0, count: 6)
            for i in stride(from: 5, through: 0, by: -1) {
                x[i] = (h[i][6] - stride(from: i + 1, to: 6, by: 1).reduce(0) { $0 + h[i][$1] * x[$1] }) / h[i][i]
            }
            let rotation = SIMD3(x[0], x[1], x[2]), shift = SIMD3(x[3], x[4], x[5])
            guard rotation.x.isFinite, shift.x.isFinite, simd_length(shift) < 0.03, simd_length(rotation) < 0.03 else { return correction }
            let angle = simd_length(rotation)
            var step = angle > 1e-7 ? simd_float4x4(simd_quatf(angle: angle, axis: rotation / angle)) : matrix_identity_float4x4
            let moved = step * SIMD4(center, 0)
            step[3] = SIMD4(center - SIMD3(moved.x, moved.y, moved.z) + shift, 1)
            current = step * current
        }
        // Az ARKit-állástól legfeljebb néhány centit térhetünk el.
        let original = SIMD3(pose[3].x, pose[3].y, pose[3].z)
        let moved = current * pose[3]
        let angle = abs(simd_quatf(current).angle)
        guard simd_distance(SIMD3(moved.x, moved.y, moved.z), original) < 0.04, min(angle, 2 * .pi - angle) < 0.035 else { return correction }
        return current
    }
}

/// Megszűrt mélységkép pixelenkénti súllyal.
struct DepthFrame {
    let width: Int, height: Int
    var depth: [Float], weight: [Float]

    init(_ image: DepthImage, _ view: CameraView) {
        width = image.width; height = image.height
        let w = width, h = height
        var depth = [Float](repeating: 0, count: w * h), weight = depth
        let cam = Projector(view, transform: matrix_identity_float4x4)
        let raw = image.depth
        for y in 1..<max(1, h - 1) {
            for x in 1..<max(1, w - 1) {
                let i = y * w + x, d = raw[i], c = image.confidence[i]
                if !(d >= 0.25 && d <= 4) || c == 0 { continue }
                let l = raw[i - 1], r = raw[i + 1], u = raw[i - w], b = raw[i + w]
                // Mélységugrás (lebegő pixelek) és lyukak széle kiesik.
                let limit = 0.02 + 0.025 * d
                if l == 0 || r == 0 || u == 0 || b == 0 { continue }
                if abs(l + r - 2 * d) > limit || abs(u + b - 2 * d) > limit { continue }
                if max(abs(l - d), abs(r - d), abs(u - d), abs(b - d)) > 0.04 + 0.08 * d { continue }
                let px = Float(x) + 0.5, py = Float(y) + 0.5
                let tx = cam.world(px + 1, py, r) - cam.world(px - 1, py, l)
                let ty = cam.world(px, py + 1, b) - cam.world(px, py - 1, u)
                let n = simd_cross(tx, ty)
                let ray = cam.world(px, py, 1)
                let cosine = abs(simd_dot(n, ray)) / max(1e-9, simd_length(n) * simd_length(ray))
                depth[i] = d
                weight[i] = (c >= 2 ? 1 : 0.35) * min(1, 1 / (d * d)) * max(0.1, cosine)
            }
        }
        self.depth = depth; self.weight = weight
    }
}
