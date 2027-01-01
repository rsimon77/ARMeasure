import FloorPlanKit
import RealityKit
import SwiftUI
import UniformTypeIdentifiers

/// Egy szoba élethű 3D-modellje: készítés, bejárás, babaház. Modell nélkül az alaprajzból felhúzott egyszerű modell látszik.
struct ModelTab: View {
    let projectID: UUID, roomID: UUID
    var body: some View { RoomModelView(projectID: projectID, roomID: roomID).id(roomID) }
}

private struct RoomModelView: View {
    let projectID: UUID, roomID: UUID
    @Environment(Workspace.self) private var workspace
    @Environment(ProjectStore.self) private var store
    @AppStorage("modell3d.minoseg.mac") private var quality = ReconstructionQuality.fine
    @State private var disk = DiskState()
    @State private var preferPlan = false
    @State private var walk: MacWalkController?
    @State private var confirmPictures = false
    @State private var confirmModel = false
    @State private var showRename = false
    @State private var newName = ""
    @State private var error: String?
    private let builder = ModelBuildController.shared

    private struct DiskState: Equatable {
        var frames = 0, pictures = 0, model = 0, hasModel = false, scanned = false
        var modified: Date?
    }
    /// Ami miatt a 3D-jelenetet újra kell építeni (a bútorok átnevezése nem ilyen).
    private struct Key: Equatable { var textured: Bool, room: Room, thickness: Double, modified: Date?, scanned: Bool }

    private var folder: URL { ModelFiles.folder(store.directory(projectID), room: roomID) }
    private var thickness: Double { store.settings.defaultThickness }
    private var textured: Bool { disk.hasModel && !preferPlan }

    var body: some View {
        if let room = store.room(project: projectID, room: roomID), room.corners.count > 2 {
            content(room)
        } else {
            ContentUnavailableView("Nincs megjeleníthető szoba", systemImage: "cube.transparent")
        }
    }

    private func content(_ room: Room) -> some View {
        var stripped = room
        for i in stripped.furniture.indices { stripped.furniture[i].name = "" }
        // `scanned` előtt nincs jelenet; a lemez átnézése után a kulcs megváltozik.
        let key = Key(textured: textured, room: stripped, thickness: textured ? 0 : thickness, modified: disk.modified, scanned: disk.scanned)
        return VStack(spacing: 0) {
            bar(room)
            Divider()
            status
            if let walk { viewport(walk, room) } else { Color.clear }
        }
        .task(id: builder.job?.room) { refresh() }
        .task(id: key) {
            guard disk.scanned else { return }
            let next = controller(room)
            if let walk { next.take(viewpointFrom: walk); walk.close() }
            walk = next
            await next.load()
        }
        .onChange(of: room.furniture) { walk?.furniture = room.furniture }
        .onDisappear { walk?.close(); walk = nil }
        .confirmationDialog("Törlöd a forrásképeket?", isPresented: $confirmPictures) {
            Button("Képek törlése", role: .destructive) { remove { try ModelFiles.deletePictures(folder) } }
        } message: { Text("A kész modell megmarad, de a képek nélkül nem lehet újraépíteni.") }
        .confirmationDialog("Törlöd az élethű 3D-modellt?", isPresented: $confirmModel) {
            Button("Modell törlése", role: .destructive) {
                remove {
                    for name in [ModelFiles.model, ModelFiles.names] where FileManager.default.fileExists(atPath: folder.appending(path: name).path) {
                        try FileManager.default.removeItem(at: folder.appending(path: name))
                    }
                }
            }
        } message: {
            Text(disk.frames > 0 ? "A forrásképek megmaradnak, a modell újraépíthető." : "A forrásképek nincsenek meg, ezért csak új szkenneléssel készíthető el újra.")
        }
        .alert("Tárgy átnevezése", isPresented: $showRename) {
            TextField("Név", text: $newName)
            Button("Mentés") { rename() }
            Button("Mégse", role: .cancel) {}
        }
        .alert("A művelet nem sikerült", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("Rendben", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    // MARK: Eszközsor és állapot

    private func bar(_ room: Room) -> some View {
        HStack(spacing: 12) {
            if disk.hasModel {
                Picker("Modell", selection: $preferPlan) {
                    Text("Élethű").tag(false)
                    Text("Alaprajzi").tag(true)
                }
                .pickerStyle(.segmented).fixedSize()
                .help("Élethű: a fotókból épített modell. Alaprajzi: a javított alaprajzból felhúzott egyszerű modell.")
            }
            if let walk {
                Picker("Nézet", selection: Binding(get: { walk.mode }, set: { walk.setMode($0) })) {
                    ForEach(MacWalkController.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).fixedSize()
                Toggle("Tárgynevek", systemImage: "tag", isOn: Binding(get: { walk.showObjects }, set: { walk.showObjects = $0 }))
                    .toggleStyle(.button)
                    .help("A felismert bútorok nevének mutatása")
                if walk.mode == .walk {
                    Slider(value: Binding(get: { walk.eye }, set: { walk.eye = $0 }), in: 0.8...2.2) { Text("Szem") }
                        .frame(width: 140).help("Szemmagasság (Q/E)")
                        .accessibilityLabel("Szemmagasság")
                        .accessibilityValue("\(Format.number(Double(walk.eye), 2)) méter")
                    Text(Format.number(Double(walk.eye), 2) + " m").monospacedDigit().foregroundStyle(.secondary).accessibilityHidden(true)
                }
            }
            Spacer()
            if disk.hasModel || disk.frames > 0 {
                Menu("Modell", systemImage: "cube") {
                    if disk.frames > 0 {
                        Button(disk.hasModel ? "Újraépítés (\(quality == .fine ? "finom" : "gyors"))" : "3D-modell építése") { build() }
                            .disabled(builder.job != nil)
                        qualityPicker.pickerStyle(.inline)
                        Divider()
                        Text("Forrásképek: \(disk.frames) db, \(ModelFiles.size(disk.pictures))")
                    }
                    if disk.hasModel {
                        Text("Modell mérete: \(ModelFiles.size(disk.model))")
                        if disk.frames > 0 { Button("Forrásképek törlése…", role: .destructive) { confirmPictures = true } }
                        Button("3D-modell törlése…", role: .destructive) { confirmModel = true }
                    }
                }
                .fixedSize()
            }
            Button("USDZ mentése…", systemImage: "square.and.arrow.down") { saveUSDZ(room) }
                .help(textured ? "Az élethű modell mentése USDZ-fájlba" : "Az alaprajzi modell mentése USDZ-fájlba")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private var qualityPicker: some View {
        Picker("Minőség", selection: $quality) {
            Text("Gyors").tag(ReconstructionQuality.fast)
            Text("Finom").tag(ReconstructionQuality.fine)
        }
    }

    @ViewBuilder private var status: some View {
        if let job = builder.job, job.room == roomID {
            banner {
                ProgressView(value: job.progress) { Text(job.step) } currentValueLabel: {
                    Text(job.progress, format: .percent.precision(.fractionLength(0)))
                }
                Button("Megszakítás", role: .cancel) { builder.cancel(room: roomID) }.disabled(job.cancelling)
            }
        } else if !disk.hasModel {
            banner {
                if disk.frames > 0 {
                    Label("\(disk.frames) fénykép van ehhez a szobához. Addig az alaprajzi modellt látod.", systemImage: "photo.stack")
                    Spacer()
                    qualityPicker.pickerStyle(.segmented).fixedSize()
                    Button("3D-modell építése") { build() }.buttonStyle(.borderedProminent).disabled(builder.job != nil)
                    if builder.job != nil { Text("Egy másik szoba modellje épül.").font(.caption) }
                } else if disk.scanned {
                    Label("Ez az alaprajzból felhúzott egyszerű modell. Élethű modellhez a telefonon az „Élethű 3D-modell” kapcsolóval szkenneld be a szobát, majd az ingatlant a „3D-fotók is” kapcsolóval küldd át.",
                          systemImage: "info.circle")
                        // Alsó szélesség nélkül a legkisebb ablakmagasság a betűnként tört szövegé lenne.
                        .frame(minWidth: 280, maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        if let m = builder.messages[roomID] {
            banner { Label(m, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange); Spacer() }
        }
    }

    private func banner(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12, content: content).padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
        }
    }

    // MARK: Nézet

    private func viewport(_ walk: MacWalkController, _ room: Room) -> some View {
        ZStack {
            SceneHost(view: walk.view)
                .id(ObjectIdentifier(walk))
                .accessibilityElement()
                .accessibilityLabel("A szoba háromdimenziós képe: \(room.name)")
                .accessibilityAction(named: "Lépés előre") { walk.step(forward: 0.5) }
                .accessibilityAction(named: "Lépés hátra") { walk.step(forward: -0.5) }
                .accessibilityAction(named: "Fordulás balra") { walk.turn(.pi / 6) }
                .accessibilityAction(named: "Fordulás jobbra") { walk.turn(-.pi / 6) }
            ForEach(walk.labels) { l in
                Button { walk.select(l.id) } label: {
                    Text(l.text).font(.caption.weight(.semibold))
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(walk.selected?.id == l.id ? AnyShapeStyle(.yellow) : AnyShapeStyle(.black.opacity(0.65)), in: .capsule)
                        .foregroundStyle(walk.selected?.id == l.id ? .black : .white)
                }
                .buttonStyle(.plain)
                .position(l.point)
                .accessibilityHint("Megmutatja a méreteit")
            }
            if let p = walk.loading, walk.failure == nil {
                ProgressView("Modell betöltése…", value: p).frame(width: 220).padding()
                    .background(.regularMaterial, in: .rect(cornerRadius: 12))
            }
            if let failure = walk.failure {
                ContentUnavailableView("A modell nem tölthető be", systemImage: "exclamationmark.triangle", description: Text(failure))
                    .background(.background)
            }
        }
        .overlay(alignment: .topTrailing) {
            if let f = walk.selected { card(f, walk) }
        }
        .overlay(alignment: .bottom) {
            if walk.loading == nil {
                Text(hint(walk)).font(.caption).multilineTextAlignment(.center)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.regularMaterial, in: .capsule).padding(8)
                    .allowsHitTesting(false)
            }
        }
        .overlay { if walk.focused { Rectangle().strokeBorder(.tint, lineWidth: 2).allowsHitTesting(false) } }
        .clipped()
    }

    private func hint(_ walk: MacWalkController) -> String {
        if !walk.focused { return "Kattints a képre a billentyűs irányításhoz. Húzás: \(walk.mode == .walk ? "nézelődés" : "forgatás")." }
        return walk.mode == .walk
            ? "WASD / ↑↓: járás · ←→: fordulás · ⇧: gyorsabb · Q/E: szemmagasság · görgő: előre-hátra · dupla kattintás: odalépés"
            : "Húzás vagy nyilak: forgatás · görgő vagy csípés: nagyítás · dupla kattintás: odalépés"
    }

    private func card(_ f: Furniture, _ walk: MacWalkController) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(walk.title(f)).font(.headline)
                Spacer()
                Button { walk.select(nil) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Tárgy adatainak bezárása")
            }
            Text("Szélesség \(Format.meters(f.size.x))\nMélység \(Format.meters(f.size.y))\nMagasság \(Format.meters(f.height))").font(.callout)
            Button("Átnevezés…", systemImage: "pencil") { newName = walk.title(f); showRename = true }
        }
        .padding(12).frame(width: 230)
        .background(.regularMaterial, in: .rect(cornerRadius: 12))
        .padding(10)
    }

    // MARK: Műveletek

    private var scale: Double { ModelFiles.scale(folder, fallback: store.settings.calibration.scale) }
    private func capture(_ room: Room) -> URL? { room.captureFile.map { store.captureURL(project: projectID, file: $0) } }

    private func controller(_ room: Room) -> MacWalkController {
        let k = textured ? scale : 1
        let bottoms = ModelFiles.bottoms(room.furniture, capture: capture(room), scale: textured ? k : store.settings.calibration.scale)
        let names = ModelFiles.refinedNames(folder)
        guard textured else {
            // A nyers adat padlója a világ-koordinátákban van; az alaprajzi modellben a padló a nulla.
            let floor = bottoms.values.min() ?? 0
            return MacWalkController(source: .plan(thickness: thickness), room: room,
                                     bottoms: bottoms.mapValues { max(0, $0 - floor) }, names: names)
        }
        let file = folder.appending(path: ModelFiles.model)
        let content = WalkContent(title: room.name, room: room, scale: k, mesh: {
            guard let mesh = TexturedMesh(data: try Data(contentsOf: file, options: .mappedIfSafe)) else {
                throw BuildError("A modellfájl sérült; építsd újra.")
            }
            return mesh
        })
        return MacWalkController(source: .textured(content), room: room, bottoms: bottoms, names: names)
    }

    private func refresh() {
        let f = folder
        disk = DiskState(frames: ModelFiles.frames(f).count, pictures: ModelFiles.pictureBytes(f), model: ModelFiles.modelBytes(f),
                         hasModel: ModelFiles.hasModel(f), scanned: true,
                         modified: try? f.appending(path: ModelFiles.model).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
    }

    private func build() {
        guard let room = store.room(project: projectID, room: roomID) else { return }
        preferPlan = false
        builder.start(folder: folder, room: room, capture: capture(room), quality: quality, scale: store.settings.calibration.scale)
    }

    private func remove(_ action: () throws -> Void) {
        do { try action() } catch { self.error = "A törlés nem sikerült: \(error.localizedDescription)" }
        refresh()
    }

    private func rename() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let id = walk?.selected?.id else { return }
        workspace.editRoom("Tárgy átnevezése", project: projectID, room: roomID) { r in
            if let i = r.furniture.firstIndex(where: { $0.id == id }) { r.furniture[i].name = name }
        }
    }

    private func saveUSDZ(_ room: Room) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.usdz]
        panel.nameFieldStringValue = Exporter.safe("\(store.project(projectID)?.name ?? "") - \(room.name)\(textured ? "" : " (alaprajzi)")")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = textured
                ? try Data(contentsOf: ModelExport(folder: folder, name: room.name, scale: scale).write())
                : ModelExport.usdz(plan: PlanMesh.room(room, thickness: thickness))
            try data.write(to: url, options: .atomic)
        } catch {
            self.error = "A mentés nem sikerült: \(error.localizedDescription)"
        }
    }
}

private struct SceneHost: NSViewRepresentable {
    let view: MacWalkView
    func makeNSView(context: Context) -> MacWalkView { view }
    func updateNSView(_ nsView: MacWalkView, context: Context) {}
    // A RealityKit-nézet saját mérete ne szabja meg az ablakét.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MacWalkView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}
