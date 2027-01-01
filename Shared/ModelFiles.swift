import FloorPlanKit
import Foundation

/// Egy szoba 3D-modelljének mappája a projekten belül: képek, mélység, `kockak.json`, `modell.bin`.
enum ModelFiles {
    static let temporaryPrefix = "modell-ideiglenes-"
    static let list = "kockak.json", model = "modell.bin", names = "nevek.json", info = "info.json"

    static func folder(_ projectDirectory: URL, room: UUID) -> URL {
        projectDirectory.appending(path: "modell-\(room.uuidString)", directoryHint: .isDirectory)
    }

    struct Info: Codable {
        /// A szkenneléskor érvényes kalibrációs szorzó (nyers világ-koordináta → szoba).
        var scale: Double
    }

    static func scale(_ folder: URL, fallback: Double) -> Double {
        (try? Data(contentsOf: folder.appending(path: info))).flatMap { try? JSONDecoder().decode(Info.self, from: $0) }?.scale ?? fallback
    }

    static func frames(_ folder: URL) -> [Keyframe] {
        (try? Data(contentsOf: folder.appending(path: list))).flatMap { try? JSONDecoder().decode([Keyframe].self, from: $0) } ?? []
    }

    static func refinedNames(_ folder: URL) -> [UUID: String] {
        (try? Data(contentsOf: folder.appending(path: names))).flatMap { try? JSONDecoder().decode([UUID: String].self, from: $0) } ?? [:]
    }

    static func hasModel(_ folder: URL) -> Bool { FileManager.default.fileExists(atPath: folder.appending(path: model).path) }

    private static func files(_ folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
    }
    private static func isPicture(_ u: URL) -> Bool {
        let n = u.lastPathComponent
        return n == list || n.hasPrefix("kep-") || n.hasPrefix("melyseg-")
    }
    static func pictureBytes(_ folder: URL) -> Int { bytes(files(folder).filter(isPicture)) }
    static func modelBytes(_ folder: URL) -> Int { bytes(files(folder).filter { !isPicture($0) }) }
    private static func bytes(_ urls: [URL]) -> Int {
        urls.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
    static func size(_ n: Int) -> String { Int64(n).formatted(.byteCount(style: .file).locale(Locale(identifier: "hu_HU"))) }

    static func deletePictures(_ folder: URL) throws {
        for u in files(folder) where isPicture(u) { try FileManager.default.removeItem(at: u) }
    }

    /// Szoba törlésekor: a futó feldolgozás leáll, a mappa törlődik.
    @MainActor static func delete(_ projectDirectory: URL, room: UUID) {
        ModelBuildController.shared.cancel(room: room)
        try? FileManager.default.removeItem(at: folder(projectDirectory, room: room))
    }

    static func create(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var u = folder
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try u.setResourceValues(v)
    }

    /// Szabad hely bájtban.
    static func freeSpace(_ url: URL) -> Int64? {
        try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
    }

    /// A RoomPlan CapturedRoom JSON-jának használt része, hogy Macen is olvasható legyen.
    private struct Capture: Decodable {
        struct Object: Decodable { var transform: [Double], dimensions: [Double] }
        var objects: [Object]
    }

    /// A bútorok aljának magassága a szoba (kalibrált) koordinátáiban, a nyers RoomPlan-adatból.
    static func bottoms(_ furniture: [Furniture], capture: URL?, scale k: Double) -> [UUID: Double] {
        guard let capture, let data = try? Data(contentsOf: capture),
              let captured = try? JSONDecoder().decode(Capture.self, from: data),
              captured.objects.allSatisfy({ $0.transform.count == 16 && $0.dimensions.count == 3 }) else { return [:] }
        var out: [UUID: Double] = [:]
        for f in furniture {
            func miss(_ o: Capture.Object) -> Double {
                hypot(Double(o.transform[12]) * k - f.center.x, Double(o.transform[14]) * k - f.center.y)
            }
            if let o = captured.objects.min(by: { miss($0) < miss($1) }), miss(o) < 0.15 {
                out[f.id] = Double(o.transform[13] - o.dimensions[1] / 2) * k
            }
        }
        return out
    }
}
