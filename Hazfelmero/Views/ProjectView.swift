import FloorPlanKit
import SwiftUI

private struct WallRef: Hashable { var room: UUID, wall: UUID }

struct ProjectView: View {
    let projectID: UUID
    @Environment(ProjectStore.self) private var store
    @AppStorage("terv.meretek") private var dimensions = true
    @AppStorage("terv.butorok") private var furniture = true
    @AppStorage("terv.minoseg") private var quality = false
    @State private var levelID: UUID?
    @State private var openRoom: UUID?
    @State private var openWall: WallRef?
    @State private var listRoom: UUID?
    @State private var showRooms = false
    @State private var showScan = false
    @State private var showMeasure = false
    @State private var showExport = false
    @State private var showNewLevel = false
    @State private var showRenameLevel = false
    @State private var confirmDeleteLevel = false
    @State private var name = ""
    @State private var draft: PropertyDraft?

    var body: some View {
        if let project = store.project(projectID), let level = project.levels.first(where: { $0.id == levelID }) ?? project.levels.first {
            content(project, level)
        } else {
            ContentUnavailableView("Az ingatlan nem található", systemImage: "questionmark.folder")
        }
    }

    private func content(_ project: Project, _ level: Level) -> some View {
        VStack(spacing: 0) {
            levelBar(project, level)
            if level.rooms.isEmpty {
                ContentUnavailableView("Még nincs szoba: \(level.name)", systemImage: "viewfinder",
                                       description: Text("Egyszerre egy szobát szkennelj: koppints az „Új szoba szkennelése” gombra, és járd körbe. A szobák együtt adják a szint alaprajzát."))
                    .frame(maxHeight: .infinity)
            } else {
                PlanCanvas(rooms: level.rooms, thickness: store.settings.defaultThickness, options: options,
                           onWall: { openWall = WallRef(room: $0, wall: $1) }, onRoom: { openRoom = $0 })
                    .id(level.id)
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if !level.rooms.isEmpty {
                    Button { showRooms = true } label: {
                        Label("Szobák – \(level.name) (\(level.rooms.count))", systemImage: "list.bullet")
                    }
                }
                Model3DSwitch()
                Button { levelID = level.id; showScan = true } label: {
                    VStack(spacing: 2) {
                        Label("Új szoba szkennelése", systemImage: "viewfinder").font(.headline)
                        Text("ide: \(level.name)").font(.caption)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
            }
            .padding()
            .background(.bar)
        }
        .navigationTitle(project.name)
        .navigationSubtitle(summary(project.levels.flatMap(\.rooms)))
        .toolbarTitleMenu {
            Button("Név és típus", systemImage: "pencil") { draft = PropertyDraft(project) }
        }
        .sheet(item: $draft) { d in
            PropertyEditor(draft: d) { d in store.update(projectID) { $0.name = d.name; $0.kind = d.kind } }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { showExport = true } label: { Image(systemName: "square.and.arrow.up") }
                    .accessibilityLabel("Exportálás")
                Button { showMeasure = true } label: { Image(systemName: "ruler") }
                    .accessibilityLabel("AR-mérés")
                Menu {
                    Toggle("Méretek", isOn: $dimensions)
                    Toggle("Bútorok", isOn: $furniture)
                    Toggle("Minőség színezve", isOn: $quality)
                    Picker("Színséma", selection: Binding(get: { store.settings.theme }, set: { store.settings.theme = $0 })) {
                        ForEach(PlanTheme.all) { Text($0.name).tag($0.id) }
                    }
                    .pickerStyle(.menu)
                } label: { Image(systemName: "eye") }
                    .accessibilityLabel("Megjelenítés")
            }
        }
        .navigationDestination(item: $openRoom) { RoomEditorView(projectID: projectID, roomID: $0) }
        .navigationDestination(item: $openWall) { WallEditorView(projectID: projectID, roomID: $0.room, wallID: $0.wall) }
        .navigationDestination(isPresented: $showExport) { ExportView(projectID: projectID) }
        .fullScreenCover(isPresented: $showScan) { ScanView(projectID: projectID, levelID: level.id) }
        .fullScreenCover(isPresented: $showMeasure) { ARMeasureView(title: "AR-mérés", initialMode: .planes, onResult: nil) }
        .sheet(isPresented: $showRooms, onDismiss: { openRoom = listRoom; listRoom = nil }) {
            RoomListSheet(projectID: projectID, levelID: level.id) { listRoom = $0; showRooms = false }
        }
        .nameAlert("Új szint", isPresented: $showNewLevel, text: $name) { n in
            let new = Level(name: n)
            store.update(projectID) { $0.levels.append(new) }
            levelID = new.id
        }
        .nameAlert("Szint átnevezése", isPresented: $showRenameLevel, text: $name) { n in
            store.update(projectID) { p in
                if let i = p.levels.firstIndex(where: { $0.id == level.id }) { p.levels[i].name = n }
            }
        }
        .confirmationDialog("Törlöd a(z) „\(level.name)” szintet?", isPresented: $confirmDeleteLevel, titleVisibility: .visible) {
            Button("Szint törlése", role: .destructive) { deleteLevel(level) }
        } message: { Text("A szint \(level.rooms.count) szobája a méréseivel együtt véglegesen törlődik.") }
    }

    private var options: PlanRenderer.Options {
        var o = PlanRenderer.Options()
        o.dimensions = dimensions; o.furniture = furniture; o.quality = quality
        return o
    }

    private func summary(_ rooms: [Room]) -> String {
        "\(rooms.count) szoba · \(Format.area(rooms.reduce(0) { $0 + $1.area }))"
    }

    private func levelBar(_ project: Project, _ level: Level) -> some View {
        HStack {
            Menu {
                Picker("Szint", selection: Binding(get: { level.id }, set: { levelID = $0 })) {
                    ForEach(project.levels) { Text($0.name).tag($0.id) }
                }
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text("Szint: \(level.name)").font(.headline)
                        Image(systemName: "chevron.up.chevron.down").font(.caption)
                    }
                    Text(summary(level.rooms)).font(.caption).foregroundStyle(Color.secondary)
                }
                .padding(.vertical, 6)
            }
            .accessibilityLabel("Szint: \(level.name), \(summary(level.rooms)). Szint váltása")
            Spacer()
            Menu {
                Button("Új szint", systemImage: "plus") { name = ""; showNewLevel = true }
                Button("Szint átnevezése", systemImage: "pencil") { name = level.name; showRenameLevel = true }
                Button("Szint törlése", systemImage: "trash", role: .destructive) { confirmDeleteLevel = true }
                    .disabled(project.levels.count < 2)
            } label: { Image(systemName: "square.3.layers.3d").padding(6) }
                .accessibilityLabel("Szintek kezelése")
        }
        .padding(.horizontal)
        .background(.bar)
    }

    private func deleteLevel(_ level: Level) {
        // Az áthelyezett szobák miatt egy szkennelés más szinten is használatban lehet.
        let kept = Set(store.project(projectID)?.levels.filter { $0.id != level.id }.flatMap(\.rooms).flatMap { [$0.captureFile, $0.pointsFile].compactMap { $0 } } ?? [])
        for file in level.rooms.flatMap({ [$0.captureFile, $0.pointsFile].compactMap { $0 } }) where !kept.contains(file) {
            try? FileManager.default.removeItem(at: store.captureURL(project: projectID, file: file))
        }
        for r in level.rooms { ModelFiles.delete(store.directory(projectID), room: r.id) }
        store.update(projectID) { $0.levels.removeAll { $0.id == level.id } }
        levelID = nil
    }
}

/// Egy szint szobái; innen másik szintre is áthelyezhetők.
private struct RoomListSheet: View {
    let projectID: UUID, levelID: UUID
    var onOpen: (UUID) -> Void
    @Environment(ProjectStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var moving: Room?

    var body: some View {
        let levels = store.project(projectID)?.levels ?? []
        let level = levels.first { $0.id == levelID }
        let others = levels.filter { $0.id != levelID }
        NavigationStack {
            List {
                Section {
                    ForEach(level?.rooms ?? []) { room in
                        Button { onOpen(room.id) } label: { row(room) }
                            .foregroundStyle(.primary)
                            .swipeActions(allowsFullSwipe: false) {
                                if !others.isEmpty { Button("Áthelyezés") { moving = room } }
                            }
                            .contextMenu {
                                Menu("Áthelyezés másik szintre", systemImage: "square.3.layers.3d") {
                                    ForEach(others) { l in Button(l.name) { move(room.id, to: l.id) } }
                                    if others.isEmpty { Text("Nincs másik szint") }
                                }
                            }
                    }
                } footer: {
                    Text(others.isEmpty ? "Ha van másik szint is, a szobát hosszan nyomva vagy balra húzva áthelyezheted."
                         : "Másik szintre: tartsd nyomva a szobát, vagy húzd balra.")
                }
            }
            .overlay {
                if level?.rooms.isEmpty ?? true { ContentUnavailableView("Nincs szoba ezen a szinten", systemImage: "viewfinder") }
            }
            .navigationTitle("Szobák – \(level?.name ?? "")")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Kész") { dismiss() } }
            .confirmationDialog("Melyik szintre kerüljön?", isPresented: Binding(get: { moving != nil }, set: { if !$0 { moving = nil } }),
                                titleVisibility: .visible, presenting: moving) { room in
                ForEach(others) { l in Button(l.name) { move(room.id, to: l.id) } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ room: Room) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            LabeledContent(room.name, value: Format.area(room.area))
            let weak = room.walls.filter { $0.quality?.grade == .weak }.count
            if weak > 0 {
                Label("\(weak) fal gyenge minőségű: érdemes kézzel megmérni", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    /// A szoba minden adatával együtt kerül át.
    private func move(_ room: UUID, to target: UUID) {
        store.update(projectID) { p in
            guard let from = p.levels.firstIndex(where: { $0.id == levelID }), let to = p.levels.firstIndex(where: { $0.id == target }),
                  let k = p.levels[from].rooms.firstIndex(where: { $0.id == room }) else { return }
            let moved = p.levels[from].rooms.remove(at: k)
            p.levels[to].rooms.append(moved)
        }
    }
}
