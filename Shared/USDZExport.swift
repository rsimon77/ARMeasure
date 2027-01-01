import FloorPlanKit
import simd
import Foundation
import CoreTransferable
import UniformTypeIdentifiers
import zlib

/// Textúrázott USDZ saját írással: tömörítetlen ZIP egy USDA-val és a JPEG-oldalakkal (újrakódolás nélkül).
struct ModelExport: Transferable {
    let folder: URL, name: String, scale: Double

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .usdz) { try SentTransferredFile($0.write()) }
    }

    func write() throws -> URL {
        let data = try Data(contentsOf: folder.appending(path: ModelFiles.model))
        guard let mesh = TexturedMesh(data: data) else { throw BuildError("A modellfájl nem olvasható.") }
        let safe = name.replacingOccurrences(of: "/", with: "-")
        let url = URL.temporaryDirectory.appending(path: "\(safe).usdz")
        try Self.usdz(mesh, scale: Float(scale)).write(to: url, options: .atomic)
        return url
    }

    static func usdz(_ mesh: TexturedMesh, scale k: Float) throws -> Data {
        let floor = WalkGeometry.floor(mesh.positions, normals: mesh.normals)
        let low = mesh.positions.reduce(mesh.positions.first ?? .zero) { simd_min($0, $1) }
        let high = mesh.positions.reduce(mesh.positions.first ?? .zero) { simd_max($0, $1) }
        let origin = SIMD3((low.x + high.x) / 2, floor, (low.z + high.z) / 2)

        var text = "#usda 1.0\n(\n    defaultPrim = \"Szoba\"\n    metersPerUnit = 1\n    upAxis = \"Y\"\n)\ndef Xform \"Szoba\"\n{\n"
        for (i, indices) in mesh.pageIndices.enumerated() where i < mesh.pages.count && !indices.isEmpty {
            var remap = [Int32](repeating: -1, count: mesh.positions.count)
            var points = "", uvs = "", faces = ""
            var n: Int32 = 0
            for index in indices {
                let v = Int(index)
                if remap[v] < 0 {
                    remap[v] = n; n += 1
                    let p = (mesh.positions[v] - origin) * k, t = mesh.uvs[v]
                    points += "(\(p.x),\(p.y),\(p.z)),"
                    uvs += "(\(t.x),\(1 - t.y)),"
                }
                faces += "\(remap[v]),"
            }
            text += """
            def Mesh "lap\(i)" (prepend apiSchemas = ["MaterialBindingAPI"])
            {
                uniform bool doubleSided = 1
                uniform token subdivisionScheme = "none"
                int[] faceVertexCounts = [\(String(repeating: "3,", count: indices.count / 3))]
                int[] faceVertexIndices = [\(faces)]
                point3f[] points = [\(points)]
                texCoord2f[] primvars:st = [\(uvs)] (interpolation = "vertex")
                rel material:binding = </Szoba/anyag\(i)>
            }
            def Material "anyag\(i)"
            {
                token outputs:surface.connect = </Szoba/anyag\(i)/feluet.outputs:surface>
                def Shader "feluet"
                {
                    uniform token info:id = "UsdPreviewSurface"
                    color3f inputs:diffuseColor = (0, 0, 0)
                    color3f inputs:emissiveColor.connect = </Szoba/anyag\(i)/kep.outputs:rgb>
                    float inputs:roughness = 1
                    float inputs:ior = 1
                    token outputs:surface
                }
                def Shader "uv"
                {
                    uniform token info:id = "UsdPrimvarReader_float2"
                    string inputs:varname = "st"
                    float2 outputs:result
                }
                def Shader "kep"
                {
                    uniform token info:id = "UsdUVTexture"
                    asset inputs:file = @lap\(i).jpg@
                    token inputs:sourceColorSpace = "sRGB"
                    float2 inputs:st.connect = </Szoba/anyag\(i)/uv.outputs:result>
                    float3 outputs:rgb
                }
            }

            """
        }
        text += "}\n"
        return zip([("szoba.usda", Data(text.utf8))] + mesh.pages.enumerated().map { ("lap\($0.offset).jpg", $0.element) })
    }

    /// A javított alaprajzból felhúzott egyszerű modell, anyagonként egy szín. A mennyezet kimarad, hogy belelássunk.
    static func usdz(plan: PlanMesh) -> Data {
        let colors: [PlanMesh.Kind: (String, Float)] = [.floor: ("(0.45, 0.33, 0.22)", 1), .wall: ("(0.82, 0.8, 0.76)", 1),
                                                        .furniture: ("(0.34, 0.45, 0.58)", 1), .glass: ("(0.45, 0.7, 0.9)", 0.3)]
        let solids = plan.solids.filter { $0.kind != .ceiling }
        let all = solids.flatMap(\.positions)
        let low = all.reduce(all.first ?? .zero) { simd_min($0, $1) }, high = all.reduce(all.first ?? .zero) { simd_max($0, $1) }
        let origin = SIMD3((low.x + high.x) / 2, 0, (low.z + high.z) / 2)
        var text = "#usda 1.0\n(\n    defaultPrim = \"Alaprajz\"\n    metersPerUnit = 1\n    upAxis = \"Y\"\n)\ndef Xform \"Alaprajz\"\n{\n"
        for (i, s) in solids.enumerated() {
            let points = s.positions.map { let p = $0 - origin; return "(\(p.x),\(p.y),\(p.z))" }.joined(separator: ",")
            let normals = (0..<s.indices.count / 3).map { t in
                let n = s.normal(t), v = "(\(n.x),\(n.y),\(n.z))"
                return "\(v),\(v),\(v)"
            }.joined(separator: ",")
            text += """
            def Mesh "\(s.kind.rawValue)\(i)" (prepend apiSchemas = ["MaterialBindingAPI"])
            {
                uniform token subdivisionScheme = "none"
                int[] faceVertexCounts = [\(String(repeating: "3,", count: s.indices.count / 3))]
                int[] faceVertexIndices = [\(s.indices.map(String.init).joined(separator: ","))]
                point3f[] points = [\(points)]
                normal3f[] normals = [\(normals)] (interpolation = "faceVarying")
                rel material:binding = </Alaprajz/\(s.kind.rawValue)>
            }

            """
        }
        for kind in PlanMesh.Kind.allCases where solids.contains(where: { $0.kind == kind }) {
            guard let (color, opacity) = colors[kind] else { continue }
            text += """
            def Material "\(kind.rawValue)"
            {
                token outputs:surface.connect = </Alaprajz/\(kind.rawValue)/feluet.outputs:surface>
                def Shader "feluet"
                {
                    uniform token info:id = "UsdPreviewSurface"
                    color3f inputs:diffuseColor = \(color)
                    float inputs:opacity = \(opacity)
                    float inputs:roughness = 0.9
                    token outputs:surface
                }
            }

            """
        }
        text += "}\n"
        return zip([("alaprajz.usda", Data(text.utf8))])
    }

    /// Tömörítés nélküli ZIP; az USDZ előírja, hogy minden fájl adata 64 bájtra igazodjon.
    private static func zip(_ files: [(String, Data)]) -> Data {
        var out = Data(), directory = Data()
        func put<T: FixedWidthInteger>(_ v: T, _ d: inout Data) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        for (name, data) in files {
            let offset = UInt32(out.count), crc = data.withUnsafeBytes { UInt32(crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(data.count))) }
            var padding = (64 - (out.count + 30 + name.utf8.count) % 64) % 64
            if padding > 0, padding < 4 { padding += 64 }
            put(UInt32(0x04034b50), &out); put(UInt16(20), &out); put(UInt16(0), &out); put(UInt16(0), &out); put(UInt32(0), &out)
            put(crc, &out); put(UInt32(data.count), &out); put(UInt32(data.count), &out)
            put(UInt16(name.utf8.count), &out); put(UInt16(padding), &out)
            out.append(contentsOf: name.utf8)
            if padding > 0 { put(UInt16(0x1986), &out); put(UInt16(padding - 4), &out); out.append(Data(count: padding - 4)) }
            out.append(data)
            put(UInt32(0x02014b50), &directory); put(UInt16(20), &directory); put(UInt16(20), &directory)
            put(UInt16(0), &directory); put(UInt16(0), &directory); put(UInt32(0), &directory)
            put(crc, &directory); put(UInt32(data.count), &directory); put(UInt32(data.count), &directory)
            put(UInt16(name.utf8.count), &directory); put(UInt16(0), &directory); put(UInt16(0), &directory)
            put(UInt16(0), &directory); put(UInt16(0), &directory); put(UInt32(0), &directory); put(offset, &directory)
            directory.append(contentsOf: name.utf8)
        }
        let start = UInt32(out.count)
        out.append(directory)
        put(UInt32(0x06054b50), &out); put(UInt16(0), &out); put(UInt16(0), &out)
        put(UInt16(files.count), &out); put(UInt16(files.count), &out)
        put(UInt32(directory.count), &out); put(start, &out); put(UInt16(0), &out)
        return out
    }
}
