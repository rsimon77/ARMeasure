import FloorPlanKit
import Foundation
#if canImport(RoomPlan)
import RoomPlan
#endif

enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
    case pdf = "PDF alaprajz", csv = "CSV táblázatok", dxf = "DXF (CAD)", png = "PNG képek", usdz = "USDZ 3D-modell"
    var id: Self { self }
}

/// Az exportfájlok előállítása egy egyedi ideiglenes mappába.
nonisolated struct Exporter: Sendable {
    var project: Project
    var thickness: Double
    var paper: PaperSize
    var scale: Int?
    var options: PlanRenderer.Options
    var directory: URL

    struct Failure: LocalizedError { let errorDescription: String? }

    @concurrent func run(_ formats: Set<ExportFormat>) async throws -> [URL] {
        let folder = FileManager.default.temporaryDirectory.appending(path: "export-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var used: Set<String> = [], files: [URL] = []
        func url(_ base: String, _ ext: String) -> URL {
            let clean = Self.safe(base)
            var name = "\(clean).\(ext)", k = 2
            while !used.insert(name.lowercased()).inserted { name = "\(clean) \(k).\(ext)"; k += 1 }
            return folder.appending(path: name)
        }
        func write(_ data: Data, _ to: URL) throws {
            try data.write(to: to, options: .atomic)
            files.append(to)
        }
        let levels = project.levels.filter { !$0.rooms.isEmpty }
        if formats.contains(.pdf) {
            let data = PDFExport.make(project, paper: paper, scale: scale, thickness: thickness, options: options)
            guard !data.isEmpty else { throw Failure(errorDescription: "A PDF nem készült el.") }
            try write(data, url(project.name, "pdf"))
        }
        if formats.contains(.csv) {
            for f in CSVExport.files(project, thickness: thickness) {
                try write(Data(f.content.utf8), url("\(project.name) - \((f.name as NSString).deletingPathExtension)", "csv"))
            }
        }
        for level in levels {
            let base = "\(project.name) - \(level.name)"
            if formats.contains(.dxf) { try write(Data(DXFExport.make(level, thickness: thickness).utf8), url(base, "dxf")) }
            if formats.contains(.png) {
                guard let data = PDFExport.png(level, thickness: thickness, options: options) else {
                    throw Failure(errorDescription: "A(z) „\(level.name)” szint képe nem készült el.")
                }
                try write(data, url(base, "png"))
            }
        }
        #if canImport(RoomPlan)
        if formats.contains(.usdz) {
            var groups: [UUID: [(name: String, room: CapturedRoom)]] = [:]
            for r in project.levels.flatMap(\.rooms) {
                guard let file = r.captureFile else { continue }
                let data = try Data(contentsOf: directory.appending(path: file))
                groups[r.originID ?? r.id, default: []].append((r.name, try JSONDecoder().decode(CapturedRoom.self, from: data)))
            }
            var part = 1
            for group in groups.values {
                if group.count >= 2 {
                    let target = url("\(project.name) - 3D \(part)", "usdz")
                    part += 1
                    do {
                        let builder = StructureBuilder(options: [.beautifyObjects])
                        try await builder.capturedStructure(from: group.map(\.room)).export(to: target)
                        files.append(target)
                        continue
                    } catch {
                        // Ha az összefűzés nem sikerül, szobánként exportálunk.
                        try? FileManager.default.removeItem(at: target)
                    }
                }
                for item in group {
                    let target = url("\(project.name) - \(item.name) 3D", "usdz")
                    try item.room.export(to: target)
                    files.append(target)
                }
            }
        }
        #else
        // Macen nincs RoomPlan: a javított alaprajzból felhúzott modell, szintenként.
        if formats.contains(.usdz) {
            for level in levels {
                let data = ModelExport.usdz(plan: PlanMesh.level(level.rooms, thickness: thickness))
                try write(data, url("\(project.name) - \(level.name) 3D", "usdz"))
            }
        }
        #endif
        return files
    }

    static func safe(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters).union(.newlines)
        let t = s.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return t.isEmpty ? "alaprajz" : String(t.prefix(60))
    }
}
