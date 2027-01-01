import Foundation
import simd

struct ReconstructionSettings {
    let voxel: Float, truncation: Float, triangles: Int, pages: Int, maxEdge: Float, flatError: Double
    init(_ q: ReconstructionQuality) {
        switch q {
        case .fine: voxel = 0.015; truncation = 0.06; triangles = 600_000; pages = 6; maxEdge = 0.12; flatError = 1.5e-5
        case .fast: voxel = 0.03; truncation = 0.1; triangles = 200_000; pages = 2; maxEdge = 0.2; flatError = 4e-5
        }
    }
}

extension Reconstruction {
    /// A teljes feldolgozás; a lépések idejét is visszaadja (méréshez).
    static func reconstruct(folder: URL, frames: [Keyframe], quality: ReconstructionQuality, refinePoses: Bool,
                            progress: @Sendable (Double, String) -> Void) throws -> (mesh: TexturedMesh, timings: [(String, Double)]) {
        let settings = ReconstructionSettings(quality)
        var timings: [(String, Double)] = []
        var clock = Date()
        func lap(_ name: String) { timings.append((name, -clock.timeIntervalSinceNow)); clock = Date() }
        try checkCancel()

        var views: [TextureView] = []
        var mesh: TriangleMesh
        do {
            let volume = Volume(voxel: settings.voxel, truncation: settings.truncation)
            var correction = matrix_identity_float4x4
            var integrated = 0
            for (i, frame) in frames.enumerated() {
                try checkCancel()
                progress(0.35 * Double(i) / Double(frames.count), "Mélységképek összeolvasztása")
                autoreleasepool {
                    let c = frame.camera
                    guard c.pose.count == 16, c.pose.allSatisfy(\.isFinite), c.width > 0, c.height > 0, c.fx > 0, c.fy > 0,
                          let data = try? Data(contentsOf: folder.appendingPathComponent(frame.depth)),
                          let image = DepthImage(data: data) else { return }
                    let small = c.scaled(width: image.width, height: image.height)
                    var depth = DepthFrame(image, small)
                    if refinePoses && integrated >= 3 {
                        correction = volume.refine(depth, small, c.transform, correction: correction)
                    }
                    let pose = correction * c.transform
                    volume.integrate(depth, Projector(small, transform: pose))
                    integrated += 1
                    depth.weight = [] // a textúrázáshoz már csak a mélység kell
                    views.append(TextureView(camera: c, projector: Projector(c, transform: pose),
                                             url: folder.appendingPathComponent(frame.image), depth: depth))
                }
            }
            guard integrated > 0, !volume.blocks.isEmpty else {
                throw ReconstructionError(message: "Nincs feldolgozható felvétel: a mélységképek hiányoznak, sérültek vagy nem tartalmaznak 4 méteren belüli adatot.")
            }
            lap("fúzió")
            progress(0.36, "Felület kinyerése")
            mesh = try volume.mesh(minWeight: 0.12)
            lap("marching cubes")
        }
        try checkCancel()
        progress(0.42, "Háló tisztítása")
        mesh.clean(minArea: 0.06)
        mesh.smooth(iterations: 2)
        lap("tisztítás")
        try checkCancel()
        progress(0.44, "Háló egyszerűsítése")
        try mesh.decimate(target: settings.triangles, flatError: settings.flatError, maxEdge: settings.maxEdge)
        lap("egyszerűsítés")
        guard !mesh.indices.isEmpty else {
            throw ReconstructionError(message: "Nem sikerült felületet építeni: kevés a mérés. Pásztázd végig lassabban a szobát.")
        }
        let textured = try texture(mesh, views: views, pages: settings.pages, progress: progress, lap: lap)
        progress(1, "Kész")
        return (textured, timings)
    }
}
