import CoreGraphics
import Foundation
import ImageIO
import simd
import Testing
@testable import FloorPlanKit

// MARK: - Szintetikus szoba

/// Téglalap a térben: sarok + két merőleges él.
private struct Quad {
    let o: SIMD3<Float>, u: SIMD3<Float>, v: SIMD3<Float>, color: SIMD3<Float>
    var normal: SIMD3<Float> { simd_normalize(simd_cross(u, v)) }
    func distance(_ p: SIMD3<Float>) -> Float {
        let d = p - o
        let a = min(1, max(0, simd_dot(d, u) / simd_length_squared(u))), b = min(1, max(0, simd_dot(d, v) / simd_length_squared(v)))
        return simd_distance(p, o + u * a + v * b)
    }
}

private struct Room {
    var quads: [Quad] = []
    /// Az utolsó ennyi téglalap az ajtó mögötti háttér.
    let backdrop = 1
    let w: Float, h: Float, d: Float

    init(_ w: Float, _ h: Float, _ d: Float) {
        self.w = w; self.h = h; self.d = d
        func add(_ o: SIMD3<Float>, _ u: SIMD3<Float>, _ v: SIMD3<Float>, _ c: SIMD3<Float>) { quads.append(Quad(o: o, u: u, v: v, color: c)) }
        let x = SIMD3<Float>(1, 0, 0), y = SIMD3<Float>(0, 1, 0), z = SIMD3<Float>(0, 0, 1)
        add([0, 0, 0], x * w, z * d, [170, 120, 80])   // padló
        add([0, h, 0], x * w, z * d, [215, 215, 205])  // mennyezet
        add([0, 0, 0], z * d, y * h, [190, 90, 80])    // x = 0
        add([0, 0, d], x * w, y * h, [90, 150, 100])   // z = d
        // x = w fal ajtónyílással
        add([w, 0, 0], z * 1.0, y * h, [90, 110, 180])
        add([w, 0, 1.9], z * (d - 1.9), y * h, [90, 110, 180])
        add([w, 2.0, 1.0], z * 0.9, y * (h - 2), [90, 110, 180])
        // z = 0 fal fülkével
        let c = SIMD3<Float>(200, 170, 90)
        add([0, 0, 0], x * 1.0, y * h, c)
        add([2.0, 0, 0], x * (w - 2), y * h, c)
        add([1.0, 0, 0], x * 1.0, y * 0.8, c)
        add([1.0, 1.6, 0], x * 1.0, y * (h - 1.6), c)
        add([1.0, 0.8, -0.25], x * 1.0, y * 0.8, [160, 100, 170])
        add([1.0, 0.8, -0.25], z * 0.25, y * 0.8, [120, 80, 130])
        add([2.0, 0.8, -0.25], z * 0.25, y * 0.8, [120, 80, 130])
        add([1.0, 0.8, -0.25], x * 1.0, z * 0.25, [180, 130, 180])
        add([1.0, 1.6, -0.25], x * 1.0, z * 0.25, [180, 130, 180])
        // doboz
        let b = SIMD3<Float>(0.3, 0, d - 1.2), s: Float = 0.6
        add(b + y * s, x * s, z * s, [230, 200, 60])
        add(b, x * s, y * s, [60, 180, 190])
        add(b + z * s, x * s, y * s, [60, 180, 190])
        add(b, z * s, y * s, [220, 130, 40])
        add(b + x * s, z * s, y * s, [220, 130, 40])
        // háttér az ajtó mögött
        add([w + 1.0, -0.2, 0.3], z * 2.3, y * 2.6, [110, 110, 110])
    }

    func hit(_ origin: SIMD3<Float>, _ ray: SIMD3<Float>, _ prepared: [(SIMD3<Float>, Float, SIMD3<Float>, SIMD3<Float>)]) -> (t: Float, quad: Int) {
        var best = Float.infinity, id = -1
        for (i, q) in prepared.enumerated() {
            let denom = simd_dot(q.0, ray)
            if abs(denom) < 1e-7 { continue }
            let t = (q.1 - simd_dot(q.0, origin)) / denom
            if t <= 0.05 || t >= best { continue }
            let p = origin + ray * t - quads[i].o
            let a = simd_dot(p, q.2), b = simd_dot(p, q.3)
            if a >= 0 && a <= 1 && b >= 0 && b <= 1 { best = t; id = i }
        }
        return (best, id)
    }
    var prepared: [(SIMD3<Float>, Float, SIMD3<Float>, SIMD3<Float>)] {
        quads.map { ($0.normal, simd_dot($0.normal, $0.o), $0.u / simd_length_squared($0.u), $0.v / simd_length_squared($0.v)) }
    }

    /// Kontrasztos, nem tükörszimmetrikus minta.
    func color(_ quad: Int, _ p: SIMD3<Float>) -> SIMD3<Float> {
        let q = quads[quad]
        let a = simd_dot(p - q.o, simd_normalize(q.u)), b = simd_dot(p - q.o, simd_normalize(q.v))
        var k: Float = (Int((a / 0.2).rounded(.down)) + Int((b / 0.2).rounded(.down))) & 1 == 0 ? 1.1 : 0.65
        let fx = a / 0.45 - (a / 0.45).rounded(.down), fy = b / 0.45 - (b / 0.45).rounded(.down)
        if (fx > 0.2 && fx < 0.3 && fy > 0.2 && fy < 0.75) || (fy > 0.2 && fy < 0.3 && fx > 0.2 && fx < 0.55) { k = 0.25 } // „L” jelek
        return simd_min(q.color * k * (0.9 + 0.15 * sin(a * 3) * cos(b * 2)), SIMD3(repeating: 250))
    }

    /// Kép és mélység (az optikai tengely mentén) egy kamerából.
    func render(_ view: CameraView, gain: SIMD3<Float>, color wantColor: Bool = true) -> (Bitmap, [Float]) {
        let p = Projector(view, transform: view.transform), prep = prepared
        let image = Bitmap(width: view.width, height: view.height)
        let depth = Buffer<Float>(view.width * view.height, 0)
        parallel(view.height) { y in
            for x in 0..<view.width {
                let ray = p.world(Float(x) + 0.5, Float(y) + 0.5, 1) - p.center
                let h = hit(p.center, ray, prep)
                if h.quad < 0 { if wantColor { for k in 0..<3 { image.pixels[(y * view.width + x) * 4 + k] = 0 } }; continue }
                depth[y * view.width + x] = h.t
                if wantColor {
                    let c = simd_min(color(h.quad, p.center + ray * h.t) * gain, SIMD3(repeating: 255))
                    for k in 0..<3 { image.pixels[(y * view.width + x) * 4 + k] = UInt8(c[k]) }
                }
            }
        }
        return (image, Array(UnsafeBufferPointer(start: depth.p, count: depth.count)))
    }
}

private func lookAt(_ eye: SIMD3<Float>, _ target: SIMD3<Float>) -> simd_float4x4 {
    let f = simd_normalize(target - eye)
    let r = simd_normalize(simd_cross(f, [0, 1, 0])), u = simd_cross(r, f)
    return simd_float4x4(SIMD4(r, 0), SIMD4(u, 0), SIMD4(-f, 0), SIMD4(eye, 1))
}

private func camera(_ pose: simd_float4x4, width: Int, focal: Float = 0.72) -> CameraView {
    let h = width * 3 / 4
    return CameraView(pose: pose, fx: Float(width) * focal, fy: Float(width) * focal, cx: Float(width) / 2, cy: Float(h) / 2, width: width, height: h)
}

private func noise(_ a: Int, _ b: Int) -> Float {
    var x = UInt64(truncatingIfNeeded: a &* 0x9E37_79B9 &+ b &* 0x85EB_CA6B &+ 12345)
    x ^= x >> 13; x &*= 0xFF51_AFD7_ED55_8CCD; x ^= x >> 33
    return Float(x & 0xFFFF) / 32768 - 1
}

private func write(_ image: Bitmap, _ url: URL, _ type: String) {
    let provider = CGDataProvider(data: Data(bytes: image.pixels.p, count: image.pixels.count) as CFData)!
    let cg = CGImage(width: image.width, height: image.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: image.width * 4,
                     space: Bitmap.space, bitmapInfo: CGBitmapInfo(rawValue: Bitmap.info), provider: provider,
                     decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let dest = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
    CGImageDestinationFinalize(dest)
}

/// Kulcskockák generálása: a szoba közepe körül körbejárva, három dőlésszöggel. A megadott állás `drift` méterig csúszik.
private func capture(_ room: Room, _ folder: URL, count: Int, width: Int, drift: Float) throws -> [Keyframe] {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var frames: [Keyframe] = []
    for i in 0..<count {
        let t = Float(i) / Float(count)
        let yaw = t * 3 * 2 * .pi + 0.3
        let pitch: Float = [-0.05, -0.75, 0.6][min(2, Int(t * 3))]
        let center = SIMD3<Float>(room.w / 2, 1.45, room.d / 2)
        let eye = center + SIMD3(-cos(yaw) * room.w * 0.22, 0.12 * sin(yaw * 2.3), -sin(yaw) * room.d * 0.22)
        let pose = lookAt(eye, eye + SIMD3(cos(yaw) * cos(pitch), sin(pitch), sin(yaw) * cos(pitch)))
        let view = camera(pose, width: width, focal: 0.68)
        let exposure = 1 + 0.12 * noise(i, 1)
        let gain = SIMD3<Float>(exposure * (1 + 0.03 * noise(i, 2)), exposure, exposure * (1 + 0.03 * noise(i, 3)))
        write(room.render(view, gain: gain).0, folder.appendingPathComponent("kep-\(i).heic"), "public.heic")

        let small = camera(pose, width: 256, focal: 0.68)
        var (_, depth) = room.render(small, gain: .one, color: false)
        for j in depth.indices where depth[j] > 0 { depth[j] += noise(i, j) * (0.003 + 0.0015 * depth[j] * depth[j]) }
        let image = DepthImage(width: 256, height: 192, depth: depth, confidence: [UInt8](repeating: 2, count: depth.count))
        try image.encoded().write(to: folder.appendingPathComponent("melyseg-\(i).bin"))

        var reported = view
        let shift = sin(t * .pi * 2.5) * drift
        var moved = pose
        moved[3] += SIMD4(shift, shift * 0.4, -shift * 0.8, 0)
        reported = camera(moved, width: width, focal: 0.68)
        frames.append(Keyframe(camera: reported, image: "kep-\(i).heic", depth: "melyseg-\(i).bin"))
    }
    return frames
}

// MARK: - Mérések

private func decodePages(_ mesh: TexturedMesh) -> [Bitmap] {
    mesh.pages.map { data in
        let image = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(data as CFData, nil)!, 0, nil)!
        return Bitmap(image: image, width: image.width, height: image.height)!
    }
}

/// A textúrázott háló kirajzolása (perspektivikusan helyes UV-vel).
private func draw(_ mesh: TexturedMesh, _ view: CameraView) -> (Bitmap, [Float]) {
    let pages = decodePages(mesh)
    let p = Projector(view, transform: view.transform)
    let out = Bitmap(width: view.width, height: view.height)
    for i in 0..<out.width * out.height { for k in 0..<3 { out.pixels[i * 4 + k] = 0 } }
    var z = [Float](repeating: .infinity, count: view.width * view.height)
    for (page, indices) in mesh.pageIndices.enumerated() {
        let tex = pages[page]
        for t in stride(from: 0, to: indices.count, by: 3) {
            let ids = (0..<3).map { Int(indices[t + $0]) }
            let c = ids.map { p.camera(mesh.positions[$0]) }
            if c.contains(where: { $0.z < 0.05 }) { continue }
            let s = c.map { p.pixel($0) }
            let area = (s[1].x - s[0].x) * (s[2].y - s[0].y) - (s[1].y - s[0].y) * (s[2].x - s[0].x)
            if abs(area) < 1e-9 { continue }
            let lo = simd_max(.zero, simd_min(s[0], simd_min(s[1], s[2])).rounded(.down))
            let hi = simd_min(SIMD2(Float(view.width - 1), Float(view.height - 1)), simd_max(s[0], simd_max(s[1], s[2])).rounded(.up))
            if lo.x > hi.x || lo.y > hi.y { continue }
            for y in Int(lo.y)...Int(hi.y) {
                for x in Int(lo.x)...Int(hi.x) {
                    let q = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
                    let u = ((s[1].x - q.x) * (s[2].y - q.y) - (s[1].y - q.y) * (s[2].x - q.x)) / area
                    let v = ((s[2].x - q.x) * (s[0].y - q.y) - (s[2].y - q.y) * (s[0].x - q.x)) / area
                    let w = 1 - u - v
                    if u < -1e-4 || v < -1e-4 || w < -1e-4 { continue }
                    let inv = u / c[0].z + v / c[1].z + w / c[2].z
                    let depth = 1 / inv
                    if depth >= z[y * view.width + x] { continue }
                    z[y * view.width + x] = depth
                    let a = mesh.uvs[ids[0]] * (u / c[0].z), b = mesh.uvs[ids[1]] * (v / c[1].z), d = mesh.uvs[ids[2]] * (w / c[2].z)
                    let uv = (a + b + d) * depth
                    let color = tex.sample(uv.x * Float(tex.width), uv.y * Float(tex.height))
                    for k in 0..<3 { out.pixels[(y * view.width + x) * 4 + k] = UInt8(max(0, min(255, color[k]))) }
                }
            }
        }
    }
    return (out, z)
}

private struct Report { var mean: Float, p95: Float, coverage: Float, difference: Float, missing: Float, bad: Float }

private func evaluate(_ mesh: TexturedMesh, _ room: Room, _ frames: [Keyframe], png: URL?) -> Report {
    var errors: [Float] = []
    var cells: Set<SIMD3<Int32>> = []
    let cell: Float = 0.03
    for indices in mesh.pageIndices {
        for t in stride(from: 0, to: indices.count, by: 3) {
            let a = mesh.positions[Int(indices[t])], b = mesh.positions[Int(indices[t + 1])], c = mesh.positions[Int(indices[t + 2])]
            for p in [a, (a + b + c) / 3] { errors.append(room.quads.map { $0.distance(p) }.min()!) }
            let n = max(1, Int(max(simd_distance(a, b), simd_distance(a, c)) / 0.015) + 1)
            for i in 0...n {
                for j in 0...(n - i) {
                    let p = a + (b - a) * (Float(i) / Float(n)) + (c - a) * (Float(j) / Float(n))
                    cells.insert(SIMD3<Int32>((p / cell).rounded(.down)))
                }
            }
        }
    }
    errors.sort()

    // Lefedettség: a kamerák által jól látott felületpontok mekkora része van meg.
    let prep = room.prepared
    var seen = 0, covered = 0
    for (i, q) in room.quads.dropLast(room.backdrop).enumerated() {
        let nu = max(1, Int(simd_length(q.u) / 0.08)), nv = max(1, Int(simd_length(q.v) / 0.08))
        for a in 0..<nu {
            for b in 0..<nv {
                let p = q.o + q.u * ((Float(a) + 0.5) / Float(nu)) + q.v * ((Float(b) + 0.5) / Float(nv))
                let visible = frames.contains { f in
                    let cam = Projector(f.camera, transform: f.camera.transform)
                    let c = cam.camera(p)
                    if c.z < 0.35 || c.z > 3.5 { return false }
                    let s = cam.pixel(c)
                    if s.x < 40 || s.y < 40 || s.x > Float(cam.width - 40) || s.y > Float(cam.height - 40) { return false }
                    let h = room.hit(cam.center, p - cam.center, prep)
                    return h.quad == i || h.t > 0.995
                }
                if !visible { continue }
                seen += 1
                let k = SIMD3<Int32>((p / cell).rounded(.down))
                var found = false
                for dx in -1...1 { for dy in -1...1 { for dz in -1...1 where cells.contains(k &+ SIMD3(Int32(dx), Int32(dy), Int32(dz))) { found = true } } }
                if found { covered += 1 }
            }
        }
    }

    // Új nézőpont: a kirajzolt háló és a valódi szoba összevetése.
    let view = camera(lookAt([room.w * 0.8, 1.7, room.d * 0.85], [room.w * 0.3, 0.8, room.d * 0.15]), width: png == nil ? 480 : 1280, focal: 0.55)
    let truth = room.render(view, gain: .one)
    let image = draw(mesh, view)
    var diff = 0.0, n = 0, missing = 0, total = 0, bad = 0
    for i in 0..<view.width * view.height where truth.1[i] > 0 && truth.1[i] < 3.5 {
        total += 1
        if !image.1[i].isFinite { missing += 1; continue }
        var d = 0
        for k in 0..<3 { d += abs(Int(image.0.pixels[i * 4 + k]) - Int(truth.0.pixels[i * 4 + k])) }
        diff += Double(d) / 3; n += 1
        if d > 180 { bad += 1 }
    }
    if let png {
        write(image.0, png, "public.png")
        write(truth.0, png.deletingPathExtension().appendingPathExtension("valodi.png"), "public.png")
    }
    return Report(mean: errors.reduce(0, +) / Float(errors.count), p95: errors[errors.count * 95 / 100],
                  coverage: Float(covered) / Float(max(1, seen)), difference: Float(diff / Double(max(1, n))),
                  missing: Float(missing) / Float(max(1, total)), bad: Float(bad) / Float(max(1, n)))
}

private func checkStructure(_ mesh: TexturedMesh) {
    #expect(mesh.positions.count == mesh.normals.count && mesh.positions.count == mesh.uvs.count)
    #expect(mesh.pages.count == mesh.pageIndices.count && !mesh.pages.isEmpty)
    #expect(mesh.pageIndices.allSatisfy { $0.count % 3 == 0 && $0.allSatisfy { Int($0) < mesh.positions.count } })
    #expect(mesh.uvs.allSatisfy { $0.x >= 0 && $0.y >= 0 && $0.x <= 1 && $0.y <= 1 })
}

private func temporary() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("rekon-\(UUID().uuidString)") }

// MARK: - Tesztek

@Suite struct ReconstructionTests {
    @Test func szobaRekonstrukcio() throws {
        let environment = ProcessInfo.processInfo.environment
        let room = Room(3.0, 2.4, 2.8)
        let folder = temporary()
        defer { try? FileManager.default.removeItem(at: folder) }
        let frames = try capture(room, folder, count: 36, width: 480, drift: 0.015)
        let quality = ReconstructionQuality(rawValue: environment["RECON_QUALITY"] ?? "") ?? .fast
        for refine in environment["RECON_COMPARE"] == nil ? [true] : [false, true] {
            let start = Date()
            let (mesh, timings) = try Reconstruction.reconstruct(folder: folder, frames: frames, quality: quality, refinePoses: refine) { _, _ in }
            let png = environment["RECON_PNG"].map { URL(fileURLWithPath: $0) }
            let r = evaluate(mesh, room, frames, png: png)
            print("REKON refine=\(refine) \(quality) \(-start.timeIntervalSinceNow) s, \(mesh.pageIndices.reduce(0) { $0 + $1.count } / 3) háromszög, \(r)")
            print("REKON", timings.map { "\($0.0): \(String(format: "%.2f", $0.1))" }.joined(separator: ", "))
            checkStructure(mesh)
            guard refine else { continue }
            #expect(r.mean < 0.01)
            #expect(r.p95 < 0.02)
            #expect(r.coverage > 0.95)
            #expect(r.missing < 0.04)
            #expect(r.difference < 20)

            let data = mesh.encoded()
            let back = try #require(TexturedMesh(data: data))
            #expect(back.positions == mesh.positions && back.uvs == mesh.uvs && back.normals == mesh.normals)
            #expect(back.pageIndices == mesh.pageIndices && back.pages == mesh.pages)
            for cut in [0, 3, 15, 16, 100, data.count / 2, data.count - 1] { #expect(TexturedMesh(data: data.prefix(cut)) == nil) }
            var broken = data
            broken.replaceSubrange(4..<8, with: [0xFF, 0xFF, 0xFF, 0x7F])
            #expect(TexturedMesh(data: broken) == nil)
            #expect(TexturedMesh(data: data + Data([0])) == nil)
        }
    }

    @Test func melysegKodolas() throws {
        let image = DepthImage(width: 3, height: 2, depth: [0, 1.234, 3.9, 0.25, .nan, 90], confidence: [0, 1, 2, 2, 1, 0])
        let data = image.encoded()
        let back = try #require(DepthImage(data: data))
        #expect(back.width == 3 && back.height == 2 && back.confidence == image.confidence)
        #expect(abs(back.depth[1] - 1.234) < 0.001 && back.depth[4] == 0 && back.depth[5] == 0)
        #expect(DepthImage(data: data.dropLast()) == nil)
        #expect(DepthImage(data: Data()) == nil)
        var broken = data
        broken.replaceSubrange(4..<12, with: [UInt8](repeating: 0xFF, count: 8))
        #expect(DepthImage(data: broken) == nil)
        var sliced = Data([9]); sliced.append(data)
        #expect(DepthImage(data: sliced.dropFirst()) != nil)
    }

    @Test func hibakEsMegszakitas() async throws {
        let folder = temporary()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(throws: (any Error).self) { try Reconstruction.run(folder: folder, frames: [], quality: .fast) { _, _ in } }
        let missing = Keyframe(camera: camera(matrix_identity_float4x4, width: 640), image: "a.heic", depth: "a.bin")
        #expect(throws: (any Error).self) { try Reconstruction.run(folder: folder, frames: [missing], quality: .fast) { _, _ in } }
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try Reconstruction.run(folder: folder, frames: [missing], quality: .fast) { _, _ in }
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    /// Nagy eset időméréshez: RECON_BIG=<gyorsítótár-mappa> swift test -c release
    @Test func nagySzoba() throws {
        guard let path = ProcessInfo.processInfo.environment["RECON_BIG"] else { return }
        let room = Room(5.0, 2.7, 4.0)
        let folder = URL(fileURLWithPath: path)
        let manifest = folder.appendingPathComponent("kockak.json")
        var frames: [Keyframe]
        if let data = try? Data(contentsOf: manifest) {
            frames = try JSONDecoder().decode([Keyframe].self, from: data)
        } else {
            frames = try capture(room, folder, count: 300, width: 1920, drift: 0.015)
            try JSONEncoder().encode(frames).write(to: manifest)
            print("REKON adat elkészült; futtasd újra a méréshez")
            return
        }
        let last = LockedProgress()
        let peak = PeakMemory()
        let start = Date()
        let (mesh, timings) = try Reconstruction.reconstruct(folder: folder, frames: frames, quality: .fine, refinePoses: true) { p, _ in last.set(p) }
        let seconds = -start.timeIntervalSinceNow
        print("REKON nagy: \(seconds) s, csúcsmemória \(peak.stop() / 1_000_000) MB, \(mesh.pageIndices.reduce(0) { $0 + $1.count } / 3) háromszög, \(mesh.pages.count) oldal, \(mesh.encoded().count / 1_000_000) MB")
        print("REKON", timings.map { "\($0.0): \(String(format: "%.2f", $0.1))" }.joined(separator: ", "))
        #expect(last.monotone)
        checkStructure(mesh)
        let png = ProcessInfo.processInfo.environment["RECON_PNG"].map { URL(fileURLWithPath: $0) }
        print("REKON", evaluate(mesh, room, frames, png: png))
    }
}

private final class LockedProgress: @unchecked Sendable {
    private var last = 0.0
    private(set) var monotone = true
    func set(_ p: Double) { if p < last { monotone = false }; last = p }
}

/// A folyamat fizikai memóriaigényének mintavételezése.
private final class PeakMemory: @unchecked Sendable {
    private var peak: UInt64 = 0, running = true
    private let done = DispatchSemaphore(value: 0)
    init() {
        Thread.detachNewThread { [self] in
            while running {
                var info = rusage_info_current()
                _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_CURRENT, $0) } }
                peak = max(peak, info.ri_phys_footprint)
                usleep(10_000)
            }
            done.signal()
        }
    }
    func stop() -> UInt64 { running = false; done.wait(); return peak }
}
