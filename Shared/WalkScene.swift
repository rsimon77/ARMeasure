import FloorPlanKit
import simd
import ImageIO
import Foundation
import Metal
import RealityKit

/// Amit a bejárás megjelenít.
struct WalkContent {
    var title: String
    var room: Room
    /// Nyers világ-koordináta → szoba.
    var scale: Double
    /// A bútorok aljának magassága, ahol ismert.
    var bottoms: [UUID: Double] = [:]
    var names: [UUID: String] = [:]
    var mesh: @Sendable () async throws -> TexturedMesh
    var rename: ((UUID, String) -> Void)?
}

struct WalkLabel: Identifiable, Equatable {
    let id: UUID
    var text: String, point: CGPoint
}

/// A háló RealityKit-entitásokká alakítása: megvilágítás nélküli (a fotó már tartalmazza a fényeket),
/// tömörített, mipmapelt textúrákkal. A mennyezet külön, hogy a babaház-nézetben elrejthető legyen.
@MainActor
struct WalkScene {
    let shell = Entity(), ceiling = Entity()
    var floorY: Float = 0
    private(set) var materials: [UnlitMaterial] = []

    private struct Part: Sendable { var positions: [SIMD3<Float>] = [], uvs: [SIMD2<Float>] = [], indices: [UInt32] = [] }
    private struct Prepared: Sendable { var floor: Float, pages: [(Part, Part)] }

    private nonisolated static func prepare(_ mesh: TexturedMesh, scale k: Float, height: Float) async -> Prepared {
        let floor = WalkGeometry.floor(mesh.positions, normals: mesh.normals) * k
        let cut = floor + height - 0.12
        let hasNormals = mesh.normals.count == mesh.positions.count
        let pages = mesh.pageIndices.map { indices -> (Part, Part) in
            var parts = (Part(), Part())
            var maps = ([UInt32: UInt32](), [UInt32: UInt32]())
            func add(_ tri: [UInt32], _ part: inout Part, _ map: inout [UInt32: UInt32]) {
                for i in tri {
                    if let n = map[i] { part.indices.append(n); continue }
                    let n = UInt32(part.positions.count)
                    map[i] = n; part.indices.append(n)
                    part.positions.append(mesh.positions[Int(i)] * k)
                    // RealityKitben a (0,0) a kép bal alsó sarka.
                    let uv = mesh.uvs[Int(i)]
                    part.uvs.append(SIMD2(uv.x, 1 - uv.y))
                }
            }
            for t in stride(from: 0, to: indices.count - 2, by: 3) {
                var tri = [indices[t], indices[t + 1], indices[t + 2]]
                let a = mesh.positions[Int(tri[0])], b = mesh.positions[Int(tri[1])], c = mesh.positions[Int(tri[2])]
                // A körüljárás a normálisokhoz igazodik, hogy a kívülről látott falak eltűnjenek.
                if hasNormals, simd_dot(simd_cross(b - a, c - a),
                                        mesh.normals[Int(tri[0])] + mesh.normals[Int(tri[1])] + mesh.normals[Int(tri[2])]) < 0 {
                    tri.swapAt(1, 2)
                }
                if min(a.y, min(b.y, c.y)) * k > cut { add(tri, &parts.1, &maps.1) } else { add(tri, &parts.0, &maps.0) }
            }
            return parts
        }
        return Prepared(floor: floor, pages: pages)
    }

    static func load(_ mesh: TexturedMesh, scale: Float, height: Float, progress: (Double) -> Void) async throws -> WalkScene {
        var scene = WalkScene()
        let prepared = await prepare(mesh, scale: scale, height: height)
        scene.floorY = prepared.floor
        for (i, (main, top)) in prepared.pages.enumerated() where i < mesh.pages.count {
            try Task.checkCancellation()
            var material = UnlitMaterial(applyPostProcessToneMap: false)
            material.color = .init(tint: .white, texture: try await texture(mesh.pages[i]))
            material.faceCulling = .none
            scene.materials.append(material)
            for (part, parent) in [(main, scene.shell), (top, scene.ceiling)] where !part.indices.isEmpty {
                var d = MeshDescriptor()
                d.positions = MeshBuffer(part.positions)
                d.textureCoordinates = MeshBuffer(part.uvs)
                d.primitives = .triangles(part.indices)
                let entity = ModelEntity(mesh: try await MeshResource(from: [d]), materials: [material])
                entity.name = "\(i)"
                parent.addChild(entity)
            }
            progress(Double(i + 1) / Double(prepared.pages.count))
        }
        return scene
    }

    /// Babaház-nézetben a kamera felé háttal álló falak eltűnnek; bejárásnál mindkét oldal látszik (nincs lyuk).
    func setCulling(_ back: Bool) {
        for parent in [shell, ceiling] {
            for case let e as ModelEntity in parent.children {
                guard let i = Int(e.name), materials.indices.contains(i) else { continue }
                var m = materials[i]
                m.faceCulling = back ? .back : .none
                e.model?.materials = [m]
            }
        }
    }

    /// A kijelölt tárgy dobozának élei.
    static func outline(_ f: Furniture, bottom: Double) -> [ModelEntity] {
        let c = ObjectNamer.corners(f, bottom: bottom)
        let material = UnlitMaterial(color: .systemYellow)
        var edges: [ModelEntity] = []
        for i in 0..<8 {
            for bit in [1, 2, 4] where i & bit == 0 {
                let a = c[i], b = c[i | bit], length = simd_distance(a, b)
                guard length > 0.001 else { continue }
                let edge = ModelEntity(mesh: .generateBox(size: SIMD3(0.012, 0.012, length)), materials: [material])
                edge.position = (a + b) / 2
                edge.orientation = simd_quatf(from: SIMD3(0, 0, 1), to: (b - a) / length)
                edges.append(edge)
            }
        }
        return edges
    }

    private static func texture(_ jpeg: Data) async throws -> MaterialParameters.Texture {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw BuildError("A textúra nem olvasható.") }
        // Mipmapelt, GPU-tömörített textúra (az alapértelmezett tömörítés az eszközhöz választ formátumot).
        var options = TextureResource.CreateOptions(semantic: .color, mipmapsMode: .allocateAndGenerateAll)
        options.compression = .default
        let resource = try await TextureResource(image: image, options: options)
        let sampler = MTLSamplerDescriptor()
        sampler.minFilter = .linear; sampler.magFilter = .linear; sampler.mipFilter = .linear; sampler.maxAnisotropy = 16
        sampler.sAddressMode = .clampToEdge; sampler.tAddressMode = .clampToEdge
        return .init(resource, sampler: .init(sampler))
    }
}
