import FloorPlanKit
import Foundation
import Observation

/// Minden adat a `root` mappában van; iPhone-on ez a Documents, így a Fájlok appból is menthető.
@MainActor @Observable
final class ProjectStore {
    private(set) var projects: [Project] = []
    var settings = AppSettings() { didSet { if settings != oldValue { saveSettings() } } }
    var errorMessage: String?
    var theme: PlanTheme { PlanTheme.named(settings.theme) }

    @ObservationIgnored let root: URL
    private var settingsURL: URL { root.appending(path: "beallitasok.json") }

    init(root: URL = .documentsDirectory) {
        self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Félbeszakadt betöltés maradéka.
        try? FileManager.default.removeItem(at: importArea)
        if let d = try? Data(contentsOf: settingsURL), let s = try? JSONDecoder().decode(AppSettings.self, from: d) { settings = s }
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root.appending(path: "Projektek"), includingPropertiesForKeys: nil)) ?? []
        var broken = 0
        for d in dirs where d.hasDirectoryPath {
            let f = d.appending(path: "project.json")
            guard FileManager.default.fileExists(atPath: f.path) else { continue }
            do { projects.append(try JSONDecoder().decode(Project.self, from: Data(contentsOf: f))) } catch { broken += 1 }
        }
        projects.sort { $0.modified > $1.modified }
        if broken > 0 { errorMessage = "\(broken) ingatlan nem olvasható. A fájljai megmaradtak." }
    }

    func project(_ id: UUID) -> Project? { projects.first { $0.id == id } }
    func directory(_ id: UUID) -> URL { root.appending(path: "Projektek/\(id.uuidString)", directoryHint: .isDirectory) }
    /// Az AR-térkép helye egy koordinátarendszerhez.
    func worldMapURL(project: UUID, origin: UUID) -> URL { directory(project).appending(path: "terkep-\(origin.uuidString).arworldmap") }
    /// Egy szoba nyers RoomPlan-eredményének (CapturedRoom JSON) helye.
    func captureURL(project: UUID, file: String) -> URL { directory(project).appending(path: file) }

    func add(_ p: Project) { projects.insert(p, at: 0); save(p) }
    func update(_ id: UUID, _ change: (inout Project) -> Void) {
        guard let i = projects.firstIndex(where: { $0.id == id }) else { return }
        var p = projects[i]
        change(&p)
        guard p != projects[i] else { return }
        p.modified = Date()
        projects[i] = p
        save(p)
    }
    /// Szoba módosítása; utána a mérések kiegyenlítése mindig újrafut.
    func updateRoom(project: UUID, room: UUID, _ change: (inout Room) -> Void) {
        update(project) { p in
            for l in p.levels.indices {
                guard let r = p.levels[l].rooms.firstIndex(where: { $0.id == room }) else { continue }
                change(&p.levels[l].rooms[r])
                Adjustment.apply(to: &p.levels[l].rooms[r])
            }
        }
    }
    func room(project: UUID, room: UUID) -> Room? { self.project(project)?.levels.flatMap(\.rooms).first { $0.id == room } }
    func delete(_ id: UUID) {
        project(id)?.levels.flatMap(\.rooms).forEach { ModelBuildController.shared.cancel(room: $0.id) }
        do { try FileManager.default.removeItem(at: directory(id)); projects.removeAll { $0.id == id } }
        catch { errorMessage = "A törlés nem sikerült: \(error.localizedDescription)" }
    }

    // MARK: Betöltés

    private var importArea: URL { root.appending(path: "Betoltes", directoryHint: .isDirectory) }
    /// Még nem létező ideiglenes mappa egy betöltéshez, az adatokkal azonos köteten.
    func newImportFolder() -> URL { importArea.appending(path: UUID().uuidString, directoryHint: .isDirectory) }

    /// A kicsomagolt és ellenőrzött `staging` mappa átvétele. Cserénél előbb a teljes új mappa áll össze
    /// (a csak helyben meglévő fájlokkal együtt), és egy lépésben cserél helyet a régivel.
    @discardableResult
    func importProject(_ imported: Project, from staging: URL, asCopy: Bool) throws -> UUID {
        let fm = FileManager.default
        defer { try? fm.removeItem(at: staging) }
        var p = imported
        if asCopy {
            p.id = UUID()
            p.name += " (másolat)"
            try write(p, to: staging)
        }
        for u in try fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil) where u.lastPathComponent.hasPrefix("modell-") {
            try ModelFiles.create(u)
        }
        let target = directory(p.id)
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: target.path) {
            project(p.id)?.levels.flatMap(\.rooms).forEach { ModelBuildController.shared.cancel(room: $0.id) }
            try keepLocalFiles(of: target, in: staging)
            _ = try fm.replaceItemAt(target, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: target)
        }
        projects.removeAll { $0.id == p.id }
        projects.append(p)
        projects.sort { $0.modified > $1.modified }
        return p.id
    }

    /// Ami `old`-ban megvan, de `new`-ban nincs (pl. 3D-fotók, AR-térkép), átmásolódik (APFS-en helyfoglalás nélkül).
    private func keepLocalFiles(of old: URL, in new: URL) throws {
        let fm = FileManager.default
        for u in try fm.contentsOfDirectory(at: old, includingPropertiesForKeys: [.isDirectoryKey]) {
            let name = u.lastPathComponent
            if name.hasPrefix(ModelFiles.temporaryPrefix) { continue }
            let target = new.appending(path: name)
            var isDirectory: ObjCBool = false
            if !fm.fileExists(atPath: target.path, isDirectory: &isDirectory) {
                try fm.copyItem(at: u, to: target)
            } else if isDirectory.boolValue, try u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                try keepLocalFiles(of: u, in: target)
            }
        }
    }

    private func write(_ p: Project, to folder: URL) throws {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(p).write(to: folder.appending(path: "project.json"), options: .atomic)
    }
    private func save(_ p: Project) {
        do {
            try FileManager.default.createDirectory(at: directory(p.id), withIntermediateDirectories: true)
            try write(p, to: directory(p.id))
        } catch { errorMessage = "A mentés nem sikerült: \(error.localizedDescription)" }
    }
    private func saveSettings() {
        do { try JSONEncoder().encode(settings).write(to: settingsURL, options: .atomic) }
        catch { errorMessage = "A beállítások mentése nem sikerült: \(error.localizedDescription)" }
    }
}
