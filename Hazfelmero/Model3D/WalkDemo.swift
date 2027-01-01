#if DEBUG
import FloorPlanKit
import simd
import SwiftUI

/// Kipróbálás a szimulátorban, mesterséges textúrázott szobával. Indítási argumentum: `-seta [babahaz|targyak|szakasz|usdz|epites <kulcskocka-mappa>]`.
struct WalkthroughDemo: ViewModifier {
    private static let arguments = ProcessInfo.processInfo.arguments
    @State private var show = arguments.contains("-seta")

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: $show) {
            let option = Self.arguments.drop { $0 != "-seta" }.dropFirst().first ?? ""
            if option == "szakasz" {
                DemoSection()
            } else if option == "epites", let path = Self.arguments.last {
                DemoBuild(folder: URL(fileURLWithPath: path))
            } else {
                WalkthroughView(content: DemoRoom.content(), mode: option == "babahaz" ? .doll : .walk,
                                objects: option == "targyak", selectFirst: option == "targyak")
                    .task {
                        guard option == "usdz" else { return }
                        let data = try? ModelExport.usdz(DemoRoom.mesh(), scale: 1)
                        try? data?.write(to: URL.documentsDirectory.appending(path: "demo.usdz"))
                    }
            }
        }
    }
}

/// Valódi feldolgozás a csomag tesztjével (RECON_BIG) készült 5 × 2,7 × 4 m-es szoba képeiből.
private struct DemoBuild: View {
    let folder: URL
    private let builder = ModelBuildController.shared
    @State private var started = Date()
    @State private var seconds: Double?

    private var room: Room {
        var r = Room(name: "Tesztszoba", corners: [Vec2(0, 0), Vec2(5, 0), Vec2(5, 4), Vec2(0, 4)], height: 2.7)
        r.openings = [Opening(kind: .door, wallID: r.walls[1].id, position: 1.45 / 4, width: 0.9, height: 2)]
        return r
    }

    var body: some View {
        Group {
            if let seconds {
                let file = folder.appending(path: ModelFiles.model)
                WalkthroughView(content: WalkContent(title: "Feldolgozás: \(Int(seconds)) mp", room: room, scale: 1, mesh: {
                    guard let mesh = TexturedMesh(data: try Data(contentsOf: file)) else { throw BuildError("Sérült modell.") }
                    return mesh
                }))
            } else {
                VStack {
                    ProgressView(value: builder.job?.progress ?? 0) { Text(builder.job?.step ?? builder.messages.values.first ?? "") }
                }
                .padding()
                .task {
                    started = Date()
                    let r = room
                    builder.start(folder: folder, room: r, capture: nil, quality: .fast, scale: 1)
                    while builder.job != nil { try? await Task.sleep(for: .milliseconds(300)) }
                    if builder.messages[r.id] == nil { seconds = Date().timeIntervalSince(started) }
                }
            }
        }
    }
}

private struct DemoSection: View {
    @State private var store: ProjectStore
    private let project: Project, room: Room

    init() {
        let root = URL.temporaryDirectory.appending(path: "seta-demo", directoryHint: .isDirectory)
        let s = ProjectStore(root: root)
        var p = Project(name: "Bemutató lakás")
        let r = DemoRoom.room()
        p.levels[0].rooms = [r]
        s.add(p)
        let folder = ModelFiles.folder(s.directory(p.id), room: r.id)
        try? ModelFiles.create(folder)
        let camera = CameraView(pose: matrix_identity_float4x4, fx: 1400, fy: 1400, cx: 960, cy: 720, width: 1920, height: 1440)
        try? JSONEncoder().encode([Keyframe(camera: camera, image: "kep-0.heic", depth: "melyseg-0.bin")])
            .write(to: folder.appending(path: ModelFiles.list))
        try? Data(count: 1_400_000).write(to: folder.appending(path: "kep-0.heic"))
        _store = State(initialValue: s); project = p; room = r
    }

    var body: some View {
        NavigationStack {
            Form { Room3DSection(projectID: project.id, roomID: room.id) }.navigationTitle(room.name)
        }
        .environment(store)
    }
}

enum DemoRoom {
    private static let outline = [Vec2(0, 0), Vec2(5, 0), Vec2(5, 4), Vec2(2.4, 4), Vec2(2.4, 3), Vec2(0, 3)]

    static func room() -> Room {
        var r = Room(name: "Nappali", corners: outline, height: 2.6)
        r.openings = [Opening(kind: .door, wallID: r.walls[5].id, position: 0.5, width: 0.9, height: 2.1)]
        r.furniture = [
            Furniture(name: "Kanapé", center: Vec2(3.7, 3.45), size: Vec2(2.0, 0.9), angle: 0, height: 0.8),
            Furniture(name: "Asztal", center: Vec2(3.4, 1.9), size: Vec2(1.2, 0.7), angle: 0.25, height: 0.75),
            Furniture(name: "Szék", center: Vec2(3.4, 1.1), size: Vec2(0.5, 0.5), angle: 0.4, height: 0.9),
            Furniture(name: "Szekrény", center: Vec2(0.35, 0.8), size: Vec2(0.6, 1.4), angle: 0, height: 1.9),
            Furniture(name: "Televízió", center: Vec2(4.9, 1.8), size: Vec2(0.12, 1.3), angle: 0, height: 0.75),
        ]
        return r
    }

    static func content() -> WalkContent {
        let r = room()
        return WalkContent(title: "Bemutató lakás · \(r.name)", room: r, scale: 1, bottoms: [r.furniture[4].id: 0.9],
                           mesh: { mesh() }, rename: { _, _ in })
    }

    /// Kb. 600 ezer háromszög, hat 4096-os textúraoldal.
    static func mesh() -> TexturedMesh {
        var m = TexturedMesh()
        m.pageIndices = Array(repeating: [], count: 6)
        func quad(_ page: Int, _ o: SIMD3<Float>, _ u: SIMD3<Float>, _ v: SIMD3<Float>, uv: CGRect) {
            let step: Float = 0.018
            let nu = max(1, Int((simd_length(u) / step).rounded())), nv = max(1, Int((simd_length(v) / step).rounded()))
            let base = UInt32(m.positions.count), n = simd_normalize(simd_cross(u, v))
            for j in 0...nv {
                for i in 0...nu {
                    let a = Float(i) / Float(nu), b = Float(j) / Float(nv)
                    m.positions.append(o + u * a + v * b); m.normals.append(n)
                    // A v irány felfelé mutat, a képen viszont lefelé nő.
                    m.uvs.append(SIMD2(Float(uv.minX) + a * Float(uv.width), Float(uv.maxY) - b * Float(uv.height)))
                }
            }
            let row = UInt32(nu + 1)
            for j in 0..<UInt32(nv) {
                for i in 0..<UInt32(nu) {
                    let a = base + j * row + i
                    m.pageIndices[page] += [a, a + 1, a + row + 1, a, a + row + 1, a + row]
                }
            }
        }
        let h: Float = 2.6
        // Padló és mennyezet két téglalapból.
        for (x0, z0, x1, z1) in [(Float(0), Float(0), Float(5), Float(3)), (2.4, 3, 5, 4)] {
            let uv = CGRect(x: Double(x0 / 5), y: Double(z0 / 4), width: Double((x1 - x0) / 5), height: Double((z1 - z0) / 4))
            quad(0, SIMD3(x0, 0, z1), SIMD3(x1 - x0, 0, 0), SIMD3(0, 0, z0 - z1), uv: uv)
            quad(3, SIMD3(x0, h, z0), SIMD3(x1 - x0, 0, 0), SIMD3(0, 0, z1 - z0), uv: uv)
        }
        for i in outline.indices {
            let a = SIMD3(Float(outline[i].x), 0, Float(outline[i].y))
            let b = SIMD3(Float(outline[(i + 1) % 6].x), 0, Float(outline[(i + 1) % 6].y))
            // Az a→b irány belülről nézve balról jobbra halad.
            func part(_ s: Float, _ e: Float, _ low: Float, _ high: Float) {
                let tile = CGRect(x: Double(i % 3) / 3, y: 0, width: 1.0 / 3, height: 1)
                let uv = CGRect(x: tile.minX + Double(s) * tile.width, y: Double(1 - high / h),
                                width: Double(e - s) * tile.width, height: Double((high - low) / h))
                quad(i < 3 ? 1 : 2, a + (b - a) * s + SIMD3(0, low, 0), (b - a) * (e - s), SIMD3(0, high - low, 0), uv: uv)
            }
            if i == 5 {
                let half = 0.45 / simd_distance(a, b)
                part(0, 0.5 - half, 0, h); part(0.5 + half, 1, 0, h); part(0.5 - half, 0.5 + half, 2.1, h)
            } else {
                part(0, 1, 0, h)
            }
        }
        for (n, f) in room().furniture.enumerated() {
            let c = ObjectNamer.corners(f, bottom: n == 4 ? 0.9 : 0)
            let tile = CGRect(x: Double(n % 3) / 3, y: 0, width: 1.0 / 3, height: 1)
            for (o, u, v) in [(1, 0, 5), (3, 1, 7), (2, 3, 6), (0, 2, 4), (4, 6, 5)] {
                quad(n < 3 ? 4 : 5, c[o], c[u] - c[o], c[v] - c[o], uv: tile)
            }
        }
        m.pages = [floorPage(), wallPage(0), wallPage(3), ceilingPage(), furniturePage(0), furniturePage(3)]
        return m
    }

    private static func page(_ draw: (CGContext, CGFloat) -> Void) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1; format.opaque = true
        let size = CGFloat(4096)
        return UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format)
            .jpegData(withCompressionQuality: 0.85) { draw($0.cgContext, size) }
    }

    private static func fill(_ c: CGContext, _ r: CGRect, _ hue: CGFloat, _ sat: CGFloat, _ value: CGFloat) {
        c.setFillColor(UIColor(hue: hue, saturation: sat, brightness: value, alpha: 1).cgColor)
        c.fill(r)
    }

    private static func text(_ s: String, at p: CGPoint, size: CGFloat) {
        (s as NSString).draw(at: p, withAttributes: [.font: UIFont.boldSystemFont(ofSize: size), .foregroundColor: UIColor.black])
    }

    private static func floorPage() -> Data {
        page { c, s in
            for row in 0..<24 {
                for i in -1..<5 {
                    let w = s / 4, h = s / 24, x = CGFloat(i) * w + CGFloat(row * 7 % 11) / 11 * w
                    let r = CGRect(x: x, y: CGFloat(row) * h, width: w, height: h)
                    fill(c, r, 0.08, 0.55, 0.52 + CGFloat((row * 13 + i * 5 + 40) % 9) * 0.025)
                    c.setStrokeColor(UIColor(white: 0.15, alpha: 0.6).cgColor); c.stroke(r, width: 5)
                }
            }
        }
    }

    private static func wallPage(_ first: Int) -> Data {
        page { c, s in
            for k in 0..<3 {
                let x = CGFloat(k) * s / 3, w = s / 3, i = first + k
                fill(c, CGRect(x: x, y: 0, width: w, height: s), [0.12, 0.55, 0.33, 0.02, 0.62, 0.10][i], 0.16, 0.92)
                fill(c, CGRect(x: x, y: s * 0.95, width: w, height: s * 0.05), 0, 0, 0.98)
                // Kép a falon, felirattal a tájolás ellenőrzéséhez.
                fill(c, CGRect(x: x + w * 0.25, y: s * 0.3, width: w * 0.5, height: s * 0.2), 0, 0, 0.2)
                fill(c, CGRect(x: x + w * 0.28, y: s * 0.315, width: w * 0.44, height: s * 0.17), CGFloat(i) / 6, 0.6, 0.85)
                text("FENT \(i + 1)", at: CGPoint(x: x + w * 0.32, y: s * 0.33), size: s * 0.04)
            }
        }
    }

    private static func ceilingPage() -> Data {
        page { c, s in
            fill(c, CGRect(x: 0, y: 0, width: s, height: s), 0.1, 0.03, 0.96)
            fill(c, CGRect(x: s * 0.45, y: s * 0.4, width: s * 0.1, height: s * 0.125), 0.13, 0.35, 1)
        }
    }

    private static func furniturePage(_ first: Int) -> Data {
        page { c, s in
            for k in 0..<3 {
                let x = CGFloat(k) * s / 3, w = s / 3, hue = CGFloat([0.6, 0.07, 0.95, 0.09, 0.0, 0.0][first + k])
                fill(c, CGRect(x: x, y: 0, width: w, height: s), hue, first + k == 4 ? 0 : 0.5, first + k == 4 ? 0.12 : 0.55)
                c.setStrokeColor(UIColor(white: 0, alpha: 0.35).cgColor)
                for n in 0..<8 { c.stroke(CGRect(x: x + 30, y: CGFloat(n) * s / 8 + 30, width: w - 60, height: s / 8 - 60), width: 14) }
            }
        }
    }
}
#endif
