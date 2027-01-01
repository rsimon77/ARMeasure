import FloorPlanKit
import Observation
import SwiftUI

/// Az ablak állapota: mi van kijelölve, és minden módosítás visszavonhatóan ezen megy át.
@MainActor @Observable
final class Workspace {
    enum Tab: String, CaseIterable, Identifiable { case plan = "Alaprajz", contour = "Kontúr", model = "3D"; var id: Self { self } }
    enum Zoom { case fit, zoomIn, zoomOut }

    let store: ProjectStore
    var projectID: UUID? { didSet { remember(projectID, "ablak.ingatlan") } }
    var levelID: UUID? { didSet { remember(levelID, "ablak.szint") } }
    var roomID: UUID? { didSet { remember(roomID, "ablak.szoba"); if roomID != oldValue { wallID = nil } } }
    var wallID: UUID?
    var tab = Tab.plan { didSet { UserDefaults.standard.set(tab.rawValue, forKey: "ablak.lap"); if tab != .plan { placing = false } } }
    var showInspector = UserDefaults.standard.object(forKey: "ablak.vizsgalo") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showInspector, forKey: "ablak.vizsgalo") }
    }
    /// Elhelyezés mód a terven.
    var placing = false
    /// Az együtt szkennelt szobák együtt mozognak.
    var placeTogether = true
    /// A menüből kért nagyítás; az alaprajz hajtja végre és törli.
    var zoomRequest: Zoom?

    // Lapok és ablakok, amelyeket a menü is megnyithat.
    var showImporter = false
    var showExport = false
    var showSend = false
    var importURL: URL?
    var propertyDraft: PropertySheet.Draft?

    @ObservationIgnored weak var undoManager: UndoManager?

    init(store: ProjectStore) {
        self.store = store
        let d = UserDefaults.standard
        func id(_ key: String) -> UUID? { d.string(forKey: key).flatMap(UUID.init) }
        projectID = id("ablak.ingatlan"); levelID = id("ablak.szint"); roomID = id("ablak.szoba")
        tab = d.string(forKey: "ablak.lap").flatMap(Tab.init) ?? .plan
        validate()
    }

    var project: Project? { projectID.flatMap(store.project) }
    var level: Level? { project?.levels.first { $0.id == levelID } }
    var room: Room? { projectID.flatMap { p in roomID.flatMap { store.room(project: p, room: $0) } } }
    /// A rajzon mutatott szint: a kijelölt, különben az első.
    var shownLevel: Level? { level ?? project?.levels.first }

    // MARK: Kijelölés

    func select(project: UUID?, level: UUID? = nil, room: UUID? = nil) {
        projectID = project
        levelID = level ?? room.flatMap { r in project.flatMap(store.project)?.levels.first { $0.rooms.contains { $0.id == r } }?.id }
        roomID = room
    }

    /// Törölt vagy lecserélt elemre ne mutasson a kijelölés.
    func validate() {
        guard let p = project ?? store.projects.first else { select(project: nil); return }
        if projectID != p.id { select(project: p.id); return }
        if let r = roomID {
            if let l = p.levels.first(where: { $0.rooms.contains { $0.id == r } }) { if levelID != l.id { levelID = l.id } }
            else { roomID = nil }
        }
        if let l = levelID, !p.levels.contains(where: { $0.id == l }) { levelID = nil }
        if let w = wallID, room?.wallIndex(w) == nil { wallID = nil }
    }

    private func remember(_ id: UUID?, _ key: String) { UserDefaults.standard.set(id?.uuidString, forKey: key) }

    // MARK: Módosítás

    /// Visszavonható módosítás. `name` a Szerkesztés menüben jelenik meg („Visszavonás: …”).
    func edit(_ name: String, project id: UUID, _ change: (inout Project) -> Void) {
        guard let old = store.project(id) else { return }
        store.update(id, change)
        registerUndo(name, id, old)
    }
    /// Szoba visszavonható módosítása; a mérések kiegyenlítése utána mindig újrafut.
    func editRoom(_ name: String, project id: UUID, room: UUID, _ change: (inout Room) -> Void) {
        guard let old = store.project(id) else { return }
        store.updateRoom(project: id, room: room, change)
        registerUndo(name, id, old)
    }
    private func registerUndo(_ name: String, _ id: UUID, _ old: Project) {
        guard let undoManager, let new = store.project(id), new != old else { return }
        undoManager.registerUndo(withTarget: self) { w in
            MainActor.assumeIsolated {
                guard let current = w.store.project(id) else { return }
                w.store.update(id) { $0 = old }
                w.registerUndo(name, id, current)
                w.validate()
            }
        }
        undoManager.setActionName(name)
    }
    /// Törlés és betöltés után a régi állapotok nem állíthatók vissza.
    func clearUndo() { undoManager?.removeAllActions() }

    /// Szoba (és igény szerint az együtt szkennelt szobák) mozgatása a terven.
    func move(room id: UUID, by t: Rigid2, name: String) {
        guard let projectID else { return }
        let together = placeTogether
        edit(name, project: projectID) { p in
            let origin = p.levels.flatMap(\.rooms).first { $0.id == id }?.originID
            let shared = together ? origin : nil
            for l in p.levels.indices {
                for r in p.levels[l].rooms.indices {
                    let room = p.levels[l].rooms[r]
                    if room.id == id || (shared != nil && room.originID == shared) {
                        p.levels[l].rooms[r].placement = room.placement.then(t)
                    }
                }
            }
            guard let shared else { return }
            if let k = p.origins.firstIndex(where: { $0.id == shared }) { p.origins[k].placement = p.origins[k].placement.then(t) }
            else { p.origins.append(ScanOrigin(id: shared, placement: t)) }
        }
    }

    /// A szoba minden adatával együtt kerül át.
    func moveRoom(_ room: UUID, toLevel target: UUID, project id: UUID) {
        edit("Szoba áthelyezése", project: id) { p in
            guard let from = p.levels.firstIndex(where: { $0.rooms.contains { $0.id == room } }),
                  let to = p.levels.firstIndex(where: { $0.id == target }), from != to,
                  let k = p.levels[from].rooms.firstIndex(where: { $0.id == room }) else { return }
            let moved = p.levels[from].rooms.remove(at: k)
            p.levels[to].rooms.append(moved)
        }
        if roomID == room { levelID = target }
    }

    // MARK: Törlés (nem vonható vissza)

    func deleteProject(_ id: UUID) {
        store.delete(id)
        clearUndo()
        validate()
    }

    func deleteLevel(_ level: UUID, project id: UUID) {
        guard let p = store.project(id), p.levels.count > 1, let l = p.levels.first(where: { $0.id == level }) else { return }
        store.update(id) { $0.levels.removeAll { $0.id == level } }
        deleteFiles(of: l.rooms, project: id)
    }

    func deleteRoom(_ room: UUID, project id: UUID) {
        guard let r = store.room(project: id, room: room) else { return }
        store.update(id) { p in for l in p.levels.indices { p.levels[l].rooms.removeAll { $0.id == room } } }
        deleteFiles(of: [r], project: id)
    }

    /// Az áthelyezett vagy együtt szkennelt szobák miatt egy fájl máshol is használatban lehet.
    private func deleteFiles(of rooms: [Room], project id: UUID) {
        let others = store.project(id)?.levels.flatMap(\.rooms) ?? []
        let used = Set(others.flatMap { [$0.captureFile, $0.pointsFile].compactMap { $0 } })
        for file in rooms.flatMap({ [$0.captureFile, $0.pointsFile].compactMap { $0 } }) where !used.contains(file) {
            try? FileManager.default.removeItem(at: store.captureURL(project: id, file: file))
        }
        for r in rooms { ModelFiles.delete(store.directory(id), room: r.id) }
        clearUndo()
        validate()
    }
}
