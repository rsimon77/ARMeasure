import CoreGraphics
import Foundation
import simd

/// Kamera: ARKit-szerinti állás (kamera → világ, +x jobbra, +y fel, −z előre) és belső adatok pixelben (y lefelé nő).
public struct CameraView: Codable, Sendable, Hashable {
    /// A 4×4-es mátrix oszlopfolytonosan.
    public var pose: [Float]
    public var fx: Float, fy: Float, cx: Float, cy: Float
    public var width: Int, height: Int
    public init(pose: simd_float4x4, fx: Float, fy: Float, cx: Float, cy: Float, width: Int, height: Int) {
        self.pose = (0..<4).flatMap { c in (0..<4).map { pose[c][$0] } }
        self.fx = fx; self.fy = fy; self.cx = cx; self.cy = cy; self.width = width; self.height = height
    }
    public var transform: simd_float4x4 {
        simd_float4x4((0..<4).map { c in SIMD4(pose[4 * c], pose[4 * c + 1], pose[4 * c + 2], pose[4 * c + 3]) })
    }
    /// Ugyanaz a kamera más felbontáson.
    public func scaled(width w: Int, height h: Int) -> CameraView {
        var v = self
        let kx = Float(w) / Float(width), ky = Float(h) / Float(height)
        v.fx *= kx; v.cx *= kx; v.fy *= ky; v.cy *= ky; v.width = w; v.height = h
        return v
    }
}

/// Egy kulcskocka a lemezen: `kep-N.heic` + `melyseg-N.bin`; a lista a `kockak.json` fájlban van.
public struct Keyframe: Codable, Sendable, Hashable {
    /// A színes kép kamerája (teljes felbontás).
    public var camera: CameraView
    public var image: String, depth: String
    public init(camera: CameraView, image: String, depth: String) { self.camera = camera; self.image = image; self.depth = depth }
}

/// Mélységkép méterben (0 = nincs adat) és megbízhatóság (0–2).
public struct DepthImage: Sendable {
    public var width: Int, height: Int, depth: [Float], confidence: [UInt8]
    public init(width: Int, height: Int, depth: [Float], confidence: [UInt8]) {
        self.width = width; self.height = height; self.depth = depth; self.confidence = confidence
    }
    /// Tömör bináris alak (mélység milliméterben, UInt16).
    public func encoded() -> Data {
        let n = max(0, width * height)
        var d = Data()
        d.append(le: [DepthImage.magic, UInt32(width), UInt32(height)])
        d.append(le: (0..<n).map { i -> UInt16 in
            let mm = i < depth.count ? depth[i] * 1000 : 0
            return mm > 0 && mm < 65535 ? UInt16(mm.rounded()) : 0
        })
        d.append(le: (0..<n).map { i in i < confidence.count ? confidence[i] : 0 })
        return d
    }
    private static let magic: UInt32 = 0x3150_4446 // "FDP1"
    public init?(data: Data) {
        var r = BinaryReader(data)
        guard let h: [UInt32] = r.array(3), h[0] == DepthImage.magic,
              h[1] > 0, h[2] > 0, h[1] <= 8192, h[2] <= 8192 else { return nil }
        let n = Int(h[1]) * Int(h[2])
        guard r.remaining == 3 * n, let mm: [UInt16] = r.array(n), let c: [UInt8] = r.array(n),
              c.allSatisfy({ $0 <= 2 }) else { return nil }
        self.init(width: Int(h[1]), height: Int(h[2]), depth: mm.map { Float($0) / 1000 }, confidence: c)
    }
}

public struct TriangleMesh: Sendable {
    public var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], indices: [UInt32] = []
    public init() {}
}

/// Textúrázott háló: `pages[i]` textúrához a `pageIndices[i]` háromszögek tartoznak. UV: (0,0) a kép bal felső sarka.
public struct TexturedMesh: Sendable {
    public var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], uvs: [SIMD2<Float>] = []
    public var pageIndices: [[UInt32]] = []
    /// JPEG-be kódolt textúraoldalak.
    public var pages: [Data] = []
    public init() {}
    /// Saját tömör fájlformátum.
    public func encoded() -> Data {
        var d = Data()
        d.append(le: [TexturedMesh.magic, UInt32(positions.count), UInt32(pageIndices.count), UInt32(pages.count)])
        for a in [positions, normals] { d.append(le: a.flatMap { [$0.x, $0.y, $0.z] }) }
        d.append(le: uvs.flatMap { [$0.x, $0.y] })
        for i in pageIndices { d.append(le: [UInt32(i.count)]); d.append(le: i) }
        for p in pages { d.append(le: [UInt32(p.count)]); d.append(p) }
        return d
    }
    private static let magic: UInt32 = 0x314D_5446 // "FTM1"
    public init?(data: Data) {
        var r = BinaryReader(data)
        guard let h: [UInt32] = r.array(4), h[0] == TexturedMesh.magic, h[1] <= 20_000_000,
              h[2] <= 64, h[3] == h[2] else { return nil }
        let n = Int(h[1])
        guard r.remaining >= n * 32, let p: [Float] = r.array(3 * n), let q: [Float] = r.array(3 * n),
              let t: [Float] = r.array(2 * n) else { return nil }
        self.init()
        positions = (0..<n).map { SIMD3(p[3 * $0], p[3 * $0 + 1], p[3 * $0 + 2]) }
        normals = (0..<n).map { SIMD3(q[3 * $0], q[3 * $0 + 1], q[3 * $0 + 2]) }
        uvs = (0..<n).map { SIMD2(t[2 * $0], t[2 * $0 + 1]) }
        for _ in 0..<h[2] {
            guard let c: [UInt32] = r.array(1), c[0] % 3 == 0, let i: [UInt32] = r.array(Int(c[0])),
                  i.allSatisfy({ $0 < h[1] }) else { return nil }
            pageIndices.append(i)
        }
        for _ in 0..<h[3] {
            guard let c: [UInt32] = r.array(1), let b: [UInt8] = r.array(Int(c[0])) else { return nil }
            pages.append(Data(b))
        }
        guard r.remaining == 0 else { return nil }
    }
}

public enum ReconstructionQuality: String, Codable, Sendable, CaseIterable { case fast, fine }

public enum Reconstruction {
    /// Az egész feldolgozás egy kulcskocka-mappából. `progress`: 0–1 és a lépés magyar neve. Megszakítható (Task.isCancelled).
    public static func run(folder: URL, frames: [Keyframe], quality: ReconstructionQuality,
                           progress: @Sendable (Double, String) -> Void) throws -> TexturedMesh {
        try reconstruct(folder: folder, frames: frames, quality: quality, refinePoses: true, progress: progress).mesh
    }
}
