import FloorPlanKit
import SwiftUI
import UniformTypeIdentifiers

extension PropertyKind {
    var title: String { switch self { case .house: "Ház"; case .flat: "Lakás"; case .other: "Egyéb" } }
    var icon: String { switch self { case .house: "house"; case .flat: "building.2"; case .other: "square.dashed" } }
}

/// Új ingatlan, illetve név és típus.
struct PropertySheet: View {
    struct Draft: Identifiable {
        let id = UUID()
        var projectID: UUID?
        var name = ""
        var kind: PropertyKind? = .house
        init() {}
        init(_ p: Project) { projectID = p.id; name = p.name; kind = p.kind }
    }

    @State var draft: Draft
    @Environment(Workspace.self) private var workspace
    @Environment(ProjectStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    private var name: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Form {
            TextField("Név", text: $draft.name, prompt: Text("pl. Otthon"))
            Picker("Típus", selection: $draft.kind) {
                // Régi mentésnél a típus még nincs megadva.
                if draft.projectID != nil && draft.kind == nil { Text("Nincs megadva").tag(PropertyKind?.none) }
                ForEach(PropertyKind.allCases, id: \.self) { Label($0.title, systemImage: $0.icon).tag(PropertyKind?.some($0)) }
            }
        }
        .formStyle(.grouped)
        .frame(width: 360)
        .navigationTitle(draft.projectID == nil ? "Új ingatlan" : "Ingatlan adatai")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Mégse") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Mentés") { save(); dismiss() }.disabled(name.isEmpty)
            }
        }
    }

    private func save() {
        if let id = draft.projectID {
            workspace.edit("Ingatlan adatai", project: id) { $0.name = name; $0.kind = draft.kind }
        } else {
            var p = Project(name: name)
            p.kind = draft.kind
            store.add(p)
            workspace.select(project: p.id)
        }
    }
}

/// Az ingatlan csomagolása, majd AirDrop vagy mentés.
struct SendSheet: View {
    let projectID: UUID
    @Environment(ProjectStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var photos = false
    @State private var file: URL?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Küldés iPhone-ra").font(.headline)
            Text("A „\(store.project(projectID)?.name ?? "")” ingatlan egyetlen fájlba kerül. Küldd el AirDroppal, majd a telefonon nyisd meg a Házfelmérővel.")
                .fixedSize(horizontal: false, vertical: true)
            Toggle("A 3D-modellhez készült fotók is (nagy fájl)", isOn: $photos)
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            } else if file == nil {
                ProgressView("Csomagolás…").controlSize(.small)
            }
            HStack {
                Button("Bezárás", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Mentés másként…") { if let file { save(file) } }.disabled(file == nil)
                if let file {
                    ShareLink(item: file) { Label("Megosztás…", systemImage: "square.and.arrow.up") }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("Megosztás…") {}.disabled(true)
                }
            }
        }
        .padding(20)
        .frame(width: 440)
        .task(id: photos) {
            file = nil; failure = nil
            do {
                let url = try await ProjectTransfer.export(projectID, store: store, includePhotos: photos)
                if !Task.isCancelled { file = url }
            } catch {
                if !Task.isCancelled { failure = "A csomagolás nem sikerült: \(error.localizedDescription)" }
            }
        }
    }

    private func save(_ source: URL) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.hazfelmero]
        panel.nameFieldStringValue = source.lastPathComponent
        guard panel.runModal() == .OK, let target = panel.url else { return }
        do {
            try Data(contentsOf: source, options: .mappedIfSafe).write(to: target, options: .atomic)
            dismiss()
        } catch { failure = "A mentés nem sikerült: \(error.localizedDescription)" }
    }
}
