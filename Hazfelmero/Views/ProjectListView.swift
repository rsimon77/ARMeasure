import FloorPlanKit
import SwiftUI

extension PropertyKind {
    var title: String { switch self { case .house: "Ház"; case .flat: "Lakás"; case .other: "Egyéb" } }
    var icon: String { switch self { case .house: "house"; case .flat: "building.2"; case .other: "square.dashed" } }
}

struct ProjectListView: View {
    @Binding var incoming: URL?
    @State private var pickFile = false
    @Environment(ProjectStore.self) private var store
    @State private var path: [UUID] = []
    /// Betöltéskor nő, ettől a teljes képernyőverem újraépül.
    @State private var generation = 0
    @State private var draft: PropertyDraft?
    @State private var deleting: Project?
    @State private var showAbout = false

    var body: some View {
        NavigationStack(path: $path) {
            List {
                ForEach(store.projects) { p in
                    NavigationLink(value: p.id) { row(p) }
                        .swipeActions(allowsFullSwipe: false) {
                            Button("Törlés") { deleting = p }.tint(.red)
                            Button("Szerkesztés") { draft = PropertyDraft(p) }
                        }
                        .contextMenu {
                            Button("Név és típus", systemImage: "pencil") { draft = PropertyDraft(p) }
                            Button("Törlés", systemImage: "trash", role: .destructive) { deleting = p }
                        }
                }
            }
            .overlay {
                if store.projects.isEmpty {
                    ContentUnavailableView {
                        Label("Még nincs ingatlanod", systemImage: "house")
                    } description: {
                        Text("Egy ingatlan = egy ház vagy lakás. Hozd létre, majd szkenneld be a szobáit egyenként.")
                    } actions: {
                        Button("Új ingatlan") { draft = PropertyDraft() }.buttonStyle(.borderedProminent)
                        Button("Mintaingatlan") { store.add(SampleData.project()) }
                        Button("Ingatlan betöltése fájlból…") { pickFile = true }
                    }
                }
            }
            .navigationTitle("Ingatlanjaim")
            .navigationDestination(for: UUID.self) { ProjectView(projectID: $0) }
            .navigationDestination(isPresented: $showAbout) { AboutView() }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink { SettingsView() } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Beállítások")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Button("Ingatlan betöltése fájlból…", systemImage: "square.and.arrow.down") { pickFile = true }
                        Button("Mintaingatlan", systemImage: "wand.and.stars") { store.add(SampleData.project()) }
                        Button("Névjegy", systemImage: "info.circle") { showAbout = true }
                    } label: { Image(systemName: "ellipsis.circle") }
                        .accessibilityLabel("További lehetőségek")
                    Button { draft = PropertyDraft() } label: { Image(systemName: "plus") }
                        .accessibilityLabel("Új ingatlan")
                }
            }
            .sheet(item: $draft) { d in
                PropertyEditor(draft: d) { d in
                    if let id = d.projectID {
                        store.update(id) { $0.name = d.name; $0.kind = d.kind }
                    } else {
                        var p = Project(name: d.name)
                        p.kind = d.kind
                        store.add(p)
                        path = [p.id]
                    }
                }
            }
            .confirmationDialog("Ingatlan törlése", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { p in
                Button("„\(p.name)” törlése", role: .destructive) { store.delete(p.id) }
            } message: { _ in Text("A szintek, szobák, mérések és szkennelések véglegesen törlődnek.") }
        }
        .id(generation)
        .fileImporter(isPresented: $pickFile, allowedContentTypes: [.hazfelmero]) { result in
            switch result {
            case .success(let url): incoming = url
            case .failure(let error): store.errorMessage = "A fájl nem nyitható meg: \(error.localizedDescription)"
            }
        }
        .importsProject(from: $incoming) { id in
            // Újranyitva, hogy a betöltés előtti nézetállapot ne maradjon meg.
            showAbout = false
            path = [id]
            generation += 1
        }
        .alert("Hiba", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("Rendben", role: .cancel) {}
        } message: { Text(store.errorMessage ?? "") }
        .task {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-minta"), store.projects.isEmpty { store.add(SampleData.project()) }
            #endif
        }
    }

    private func row(_ p: Project) -> some View {
        let rooms = p.levels.flatMap(\.rooms)
        return HStack(spacing: 12) {
            Image(systemName: p.kind?.icon ?? "house")
                .font(.title2).foregroundStyle(.tint).frame(width: 34)
                .accessibilityLabel(p.kind?.title ?? "Ingatlan")
            VStack(alignment: .leading, spacing: 2) {
                Text(p.name).font(.headline)
                Text("\(p.levels.count) szint · \(rooms.count) szoba · \(Format.area(rooms.reduce(0) { $0 + $1.area }))")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}

/// Az új vagy szerkesztett ingatlan neve és típusa.
struct PropertyDraft: Identifiable {
    let id = UUID()
    var projectID: UUID?
    var name = ""
    var kind: PropertyKind? = .house
    init() {}
    init(_ p: Project) { projectID = p.id; name = p.name; kind = p.kind }
}

struct PropertyEditor: View {
    @State var draft: PropertyDraft
    var onSave: (PropertyDraft) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    private var name: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Név (pl. Otthon, Kossuth utcai lakás)", text: $draft.name)
                        .focused($focused)
                        .accessibilityLabel("Ingatlan neve")
                    Picker("Típus", selection: $draft.kind) {
                        // Régi mentésnél a típus még nincs megadva.
                        if draft.projectID != nil && draft.kind == nil { Text("Nincs megadva").tag(PropertyKind?.none) }
                        ForEach(PropertyKind.allCases, id: \.self) { Label($0.title, systemImage: $0.icon).tag(PropertyKind?.some($0)) }
                    }
                } footer: {
                    Text("Egy ingatlan = egy ház vagy lakás. Ezen belül vannak a szintek, azokon a szobák.")
                }
            }
            .navigationTitle(draft.projectID == nil ? "Új ingatlan" : "Ingatlan adatai")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Mégse") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Mentés") {
                        var d = draft
                        d.name = name
                        onSave(d)
                        dismiss()
                    }
                    .disabled(name.isEmpty)
                }
            }
            .onAppear { focused = draft.projectID == nil }
        }
        .presentationDetents([.medium])
    }
}
