import FloorPlanKit
import SwiftUI
import UniformTypeIdentifiers

struct MainWindow: View {
    @Environment(Workspace.self) private var workspace
    @Environment(ProjectStore.self) private var store
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        @Bindable var workspace = workspace
        return NavigationSplitView {
            Sidebar().navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 400)
        } detail: {
            detail
                // A Kontúr lap saját 300 pontos panelje mellett a rajznak is hely kell.
                .frame(minWidth: workspace.tab == .contour ? 720 : 420, maxWidth: .infinity, minHeight: 320, maxHeight: .infinity)
                .inspector(isPresented: inspectorShown) {
                    Inspector().inspectorColumnWidth(min: 290, ideal: 330, max: 460)
                }
                .toolbar { toolbar }
        }
        .navigationTitle(workspace.project?.name ?? "Házfelmérő")
        .navigationSubtitle(subtitle)
        .onChange(of: undoManager, initial: true) { _, m in workspace.undoManager = m }
        // Máshonnan (pl. visszavonás, csere) eltűnt elemről levesszük a kijelölést.
        .onChange(of: store.projects) { workspace.validate() }
        .onOpenURL { if $0.isFileURL { workspace.importURL = $0 } }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: { $0.pathExtension.lowercased() == "hazfelmero" }) else { return false }
            workspace.importURL = url
            return true
        }
        .fileImporter(isPresented: $workspace.showImporter, allowedContentTypes: [.hazfelmero]) { result in
            switch result {
            case .success(let url): workspace.importURL = url
            case .failure(let error): store.errorMessage = error.localizedDescription
            }
        }
        .importsProject(from: $workspace.importURL) { id in
            workspace.clearUndo()
            workspace.select(project: id)
            workspace.tab = .plan
        }
        .sheet(isPresented: $workspace.showExport) {
            if let id = workspace.projectID { ExportSheet(projectID: id) }
        }
        .sheet(isPresented: $workspace.showSend) {
            if let id = workspace.projectID { SendSheet(projectID: id) }
        }
        .sheet(item: $workspace.propertyDraft) { PropertySheet(draft: $0) }
        .alert("Hiba", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("Rendben", role: .cancel) {}
        } message: { Text(store.errorMessage ?? "") }
    }

    /// A Kontúr lapnak saját panelje van; a beállítás közben megmarad.
    private var inspectorShown: Binding<Bool> {
        Binding(get: { workspace.showInspector && workspace.tab != .contour },
                set: { if workspace.tab != .contour { workspace.showInspector = $0 } })
    }

    private var subtitle: String {
        guard let level = workspace.shownLevel else { return "" }
        return "\(level.name) · \(level.rooms.count) szoba · \(Format.area(level.area))"
    }

    @ViewBuilder private var detail: some View {
        if store.projects.isEmpty {
            EmptyStateView()
        } else if let project = workspace.project, let level = workspace.shownLevel {
            switch workspace.tab {
            case .plan:
                if level.rooms.isEmpty {
                    ContentUnavailableView("Még nincs szoba: \(level.name)", systemImage: "viewfinder",
                                           description: Text("Szobát a telefonon lehet szkennelni. Itt áthúzhatsz ide szobát egy másik szintről."))
                } else {
                    PlanView(level: level).id(level.id)
                }
            case .contour:
                if let room = workspace.room { ContourTab(projectID: project.id, roomID: room.id).id(room.id) } else { pickRoom }
            case .model:
                if let room = workspace.room { ModelTab(projectID: project.id, roomID: room.id).id(room.id) } else { pickRoom }
            }
        }
    }

    private var pickRoom: some View {
        ContentUnavailableView("Válassz szobát", systemImage: "square.dashed",
                               description: Text("Jelölj ki egy szobát az oldalsávban vagy az alaprajzon."))
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        @Bindable var workspace = workspace
        ToolbarItem(placement: .principal) {
            Picker("Lap", selection: $workspace.tab) {
                ForEach(Workspace.Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .help("Lapváltás (⌘1–3)")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Toggle(isOn: $workspace.placing) { Label("Elhelyezés", systemImage: "arrow.up.and.down.and.arrow.left.and.right") }
                .help("Szobák mozgatása és forgatása a terven")
                .disabled(workspace.tab != .plan || workspace.shownLevel?.rooms.isEmpty != false)
            DisplayMenu()
            Button("Exportálás", systemImage: "square.and.arrow.up") { workspace.showExport = true }
                .help("Exportálás (⌘E)")
                .disabled(workspace.project == nil)
            Button("Küldés iPhone-ra", systemImage: "iphone.and.arrow.forward") { workspace.showSend = true }
                .help("Küldés iPhone-ra (⇧⌘E)")
                .disabled(workspace.project == nil)
            Button("Vizsgálópanel", systemImage: "sidebar.trailing") { workspace.showInspector.toggle() }
                .help("Vizsgálópanel (⌥⌘I)")
                .disabled(workspace.tab == .contour)
        }
    }
}

private struct DisplayMenu: View {
    @Environment(ProjectStore.self) private var store
    @AppStorage("terv.meretek") private var dimensions = true
    @AppStorage("terv.butorok") private var furniture = true
    @AppStorage("terv.minoseg") private var quality = false

    var body: some View {
        Menu {
            Toggle("Méretek", isOn: $dimensions)
            Toggle("Bútorok", isOn: $furniture)
            Toggle("Minőség színezve", isOn: $quality)
            Picker("Színséma", selection: Binding(get: { store.settings.theme }, set: { store.settings.theme = $0 })) {
                ForEach(PlanTheme.all) { Text($0.name).tag($0.id) }
            }
            Picker("Megjelenés", selection: Binding(get: { store.settings.appearance }, set: { store.settings.appearance = $0 })) {
                ForEach(AppAppearance.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        } label: { Label("Megjelenítés", systemImage: "eye") }
            .help("Megjelenítési beállítások")
    }
}

private struct EmptyStateView: View {
    @Environment(Workspace.self) private var workspace
    @Environment(ProjectStore.self) private var store

    var body: some View {
        ContentUnavailableView {
            Label("Hozd át a tervet a telefonról", systemImage: "iphone.and.arrow.forward")
        } description: {
            Text("""
            1. A telefonon nyisd meg az ingatlant, majd Exportálás → Átvitel Macre.
            2. Küldd el AirDroppal erre a Macre.
            3. Nyisd meg itt a kapott .hazfelmero fájlt: húzd az ablakra, kattints rá duplán, vagy válaszd a „Megnyitás…” gombot.
            """)
        } actions: {
            Button("Megnyitás…") { workspace.showImporter = true }.buttonStyle(.borderedProminent)
            Button("Új ingatlan…") { workspace.propertyDraft = .init() }
            Button("Mintaingatlan") {
                let p = SampleData.project()
                store.add(p)
                workspace.select(project: p.id)
            }
        }
    }
}
