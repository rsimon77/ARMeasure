import FloorPlanKit
import SwiftUI

private enum Item: Hashable {
    case project(UUID), level(UUID, UUID), room(UUID, UUID)
}

/// Ingatlanok → szintek → szobák.
struct Sidebar: View {
    private enum Rename { case newLevel(UUID), level(UUID, UUID), room(UUID, UUID) }

    @Environment(Workspace.self) private var workspace
    @Environment(ProjectStore.self) private var store
    @State private var collapsed: Set<UUID> = []
    @State private var rename: Rename?
    @State private var name = ""
    @State private var deleting: Item?

    var body: some View {
        List(selection: Binding(get: { selection }, set: { select($0) })) {
            ForEach(store.projects) { p in
                DisclosureGroup(isExpanded: expanded(p.id)) {
                    ForEach(p.levels) { level($0, in: p) }
                } label: {
                    Label(p.name, systemImage: p.kind?.icon ?? "house")
                        .tag(Item.project(p.id))
                        .help("\(p.kind?.title ?? "Ingatlan") · \(Format.area(p.levels.reduce(0) { $0 + $1.area }))")
                        .contextMenu {
                            Button("Név és típus…") { workspace.propertyDraft = .init(p) }
                            Button("Új szint…") { ask(.newLevel(p.id), "") }
                            Divider()
                            Button("Küldés iPhone-ra…") { workspace.select(project: p.id); workspace.showSend = true }
                            Button("Exportálás…") { workspace.select(project: p.id); workspace.showExport = true }
                            Divider()
                            Button("Törlés…", role: .destructive) { deleting = .project(p.id) }
                        }
                }
            }
        }
        .onDeleteCommand { deleting = selection }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Menu {
                    Button("Új ingatlan…") { workspace.propertyDraft = .init() }
                    Button("Új szint…") { if let id = workspace.projectID { ask(.newLevel(id), "") } }.disabled(workspace.project == nil)
                    Button("Mintaingatlan") { let p = SampleData.project(); store.add(p); workspace.select(project: p.id) }
                } label: { Label("Hozzáadás", systemImage: "plus") }
                    .menuStyle(.borderlessButton).fixedSize()
                Spacer()
            }
            .padding(8)
        }
        .nameAlert(renameTitle, isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } }), text: $name) { save($0) }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { item in
            Button("Törlés", role: .destructive) { delete(item) }
        } message: { Text(deleteMessage($0)) }
    }

    private func level(_ level: Level, in p: Project) -> some View {
        DisclosureGroup(isExpanded: expanded(level.id)) {
            ForEach(level.rooms) { room($0, level: level, in: p) }
        } label: {
            Label(level.name, systemImage: "square.3.layers.3d")
                .badge(Text(Format.area(level.area)))
                .tag(Item.level(p.id, level.id))
                .dropDestination(for: String.self) { ids, _ in
                    let rooms = ids.compactMap(UUID.init).filter { id in p.levels.contains { $0.rooms.contains { $0.id == id } } }
                    for id in rooms { workspace.moveRoom(id, toLevel: level.id, project: p.id) }
                    return !rooms.isEmpty
                }
                .contextMenu {
                    Button("Átnevezés…") { ask(.level(p.id, level.id), level.name) }
                    Button("Új szint…") { ask(.newLevel(p.id), "") }
                    Divider()
                    Button("Feljebb") { shift(level.id, -1, in: p) }.disabled(p.levels.first?.id == level.id)
                    Button("Lejjebb") { shift(level.id, 1, in: p) }.disabled(p.levels.last?.id == level.id)
                    Divider()
                    Button("Törlés…", role: .destructive) { deleting = .level(p.id, level.id) }.disabled(p.levels.count < 2)
                }
        }
    }

    private func room(_ room: Room, level: Level, in p: Project) -> some View {
        let weak = room.walls.filter { $0.quality?.grade == .weak }.count
        return HStack {
            Label(room.name, systemImage: "square.dashed")
            Spacer()
            if weak > 0 {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .help("\(weak) fal gyenge minőségű: érdemes kézzel megmérni")
                    .accessibilityLabel("\(weak) gyenge minőségű fal")
            }
        }
        .badge(Text(Format.area(room.area)))
        // Az itemProvider a listában nem veszi el a kattintást a kijelöléstől.
        .itemProvider { NSItemProvider(object: room.id.uuidString as NSString) }
        .contextMenu {
            Button("Átnevezés…") { ask(.room(p.id, room.id), room.name) }
            Button("Kontúr szerkesztése") { workspace.select(project: p.id, room: room.id); workspace.tab = .contour }
            Button("Elhelyezés a terven") { workspace.select(project: p.id, room: room.id); workspace.tab = .plan; workspace.placing = true }
            Menu("Áthelyezés másik szintre") {
                ForEach(p.levels.filter { $0.id != level.id }) { l in
                    Button(l.name) { workspace.moveRoom(room.id, toLevel: l.id, project: p.id) }
                }
                if p.levels.count < 2 { Text("Nincs másik szint") }
            }
            Divider()
            Button("Törlés…", role: .destructive) { deleting = .room(p.id, room.id) }
        }
        .tag(Item.room(p.id, room.id))
    }

    private var selection: Item? {
        guard let p = workspace.projectID else { return nil }
        if let r = workspace.roomID { return .room(p, r) }
        if let l = workspace.levelID { return .level(p, l) }
        return .project(p)
    }

    private func select(_ item: Item?) {
        switch item {
        case .project(let p): workspace.select(project: p)
        case .level(let p, let l): workspace.select(project: p, level: l)
        case .room(let p, let r): workspace.select(project: p, room: r)
        case nil: break
        }
    }

    private func expanded(_ id: UUID) -> Binding<Bool> {
        Binding(get: { !collapsed.contains(id) }, set: { if $0 { collapsed.remove(id) } else { collapsed.insert(id) } })
    }

    private func ask(_ what: Rename, _ current: String) { name = current; rename = what }

    private var renameTitle: String {
        switch rename {
        case .newLevel: "Új szint"
        case .level: "Szint átnevezése"
        case .room, nil: "Szoba átnevezése"
        }
    }

    private func save(_ name: String) {
        switch rename {
        case .newLevel(let p):
            let new = Level(name: name)
            workspace.edit("Új szint", project: p) { $0.levels.append(new) }
            workspace.select(project: p, level: new.id)
        case .level(let p, let l):
            workspace.edit("Szint átnevezése", project: p) { project in
                if let i = project.levels.firstIndex(where: { $0.id == l }) { project.levels[i].name = name }
            }
        case .room(let p, let r):
            workspace.editRoom("Szoba átnevezése", project: p, room: r) { $0.name = name }
        case nil: break
        }
    }

    private func shift(_ level: UUID, _ by: Int, in p: Project) {
        workspace.edit("Szintek sorrendje", project: p.id) { project in
            guard let i = project.levels.firstIndex(where: { $0.id == level }), project.levels.indices.contains(i + by) else { return }
            project.levels.swapAt(i, i + by)
        }
    }

    private var deleteTitle: String {
        switch deleting {
        case .project(let p): "Törlöd a(z) „\(store.project(p)?.name ?? "")” ingatlant?"
        case .level(let p, let l): "Törlöd a(z) „\(store.project(p)?.levels.first { $0.id == l }?.name ?? "")” szintet?"
        case .room(let p, let r): "Törlöd a(z) „\(store.room(project: p, room: r)?.name ?? "")” szobát?"
        case nil: ""
        }
    }

    private func deleteMessage(_ item: Item) -> String {
        let what = switch item {
        case .project: "A szintek, szobák, mérések és szkennelések véglegesen törlődnek."
        case .level(let p, let l):
            if (store.project(p)?.levels.count ?? 0) < 2 { "Az utolsó szint nem törölhető." }
            else { "A szint \(store.project(p)?.levels.first { $0.id == l }?.rooms.count ?? 0) szobája a méréseivel együtt véglegesen törlődik." }
        case .room: "A szoba a méréseivel és a szkennelésével együtt véglegesen törlődik."
        }
        return what + " Ez nem vonható vissza, és a korábbi lépések sem lesznek visszavonhatók."
    }

    private func delete(_ item: Item) {
        switch item {
        case .project(let p): workspace.deleteProject(p)
        case .level(let p, let l): workspace.deleteLevel(l, project: p)
        case .room(let p, let r): workspace.deleteRoom(r, project: p)
        }
    }
}
