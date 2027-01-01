import FloorPlanKit
import QuickLook
import SwiftUI

struct ExportView: View {
    let projectID: UUID
    @Environment(ProjectStore.self) private var store
    @State private var formats: Set<ExportFormat> = [.pdf]
    @State private var paper = PaperSize.a4
    @State private var scale: Int?
    @State private var dimensions = true
    @State private var furniture = true
    /// nil: a beállításokban választott séma.
    @State private var theme: String?
    @State private var files: [URL] = []
    @State private var preview: URL?
    @State private var busy = false
    @State private var error: String?
    @State private var includePhotos = false
    @State private var photoBytes = 0
    @State private var transfer: URL?
    @State private var packing = false

    private struct Choice: Equatable {
        var formats: Set<ExportFormat>, paper: PaperSize, scale: Int?, dimensions: Bool, furniture: Bool, theme: String
    }

    var body: some View {
        if let project = store.project(projectID) {
            form(project)
        } else {
            ContentUnavailableView("Az ingatlan nem található", systemImage: "questionmark.folder")
        }
    }

    private func form(_ project: Project) -> some View {
        let rooms = project.levels.flatMap(\.rooms)
        let hasCapture = rooms.contains { r in
            r.captureFile.map { FileManager.default.fileExists(atPath: store.captureURL(project: projectID, file: $0).path) } ?? false
        }
        return Form {
            transferSection(project)
            Section {
                ForEach(ExportFormat.allCases) { f in
                    Toggle(f.rawValue, isOn: Binding(get: { formats.contains(f) },
                                                     set: { if $0 { formats.insert(f) } else { formats.remove(f) } }))
                        .disabled(f == .usdz && !hasCapture)
                }
            } header: { Text("Formátumok") } footer: {
                Text(hasCapture ? "A 3D-modell a nyers szkennelést tartalmazza, a kézi mérések és javítások nélkül."
                     : "3D-modell nem készíthető: ennél az ingatlannál nincs mentett szkennelés.")
            }
            Section {
                Picker("Papírméret", selection: $paper) {
                    ForEach(PaperSize.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Picker("Méretarány", selection: $scale) {
                    Text("Automatikus").tag(Int?.none)
                    ForEach([50, 75, 100, 200], id: \.self) { Text("1:\($0)").tag(Int?.some($0)) }
                }
            } header: { Text("PDF") } footer: {
                if formats.contains(.pdf) { Text(scaleNotes(project)).foregroundStyle(.orange) }
            }
            Section("Tartalom (PDF és PNG)") {
                Toggle("Méretek", isOn: $dimensions)
                Toggle("Bútorok", isOn: $furniture)
                Picker("Színséma", selection: Binding(get: { theme ?? store.settings.theme }, set: { theme = $0 })) {
                    ForEach(PlanTheme.all) { Text($0.name).tag($0.id) }
                }
            }
            Section {
                Button { generate(project) } label: {
                    if busy { ProgressView("Készül…") } else { Label("Fájlok elkészítése", systemImage: "doc.badge.gearshape") }
                }
                .disabled(busy || formats.isEmpty || rooms.isEmpty)
                if !files.isEmpty {
                    ShareLink(items: files) { Label("Megosztás (\(files.count) fájl)", systemImage: "square.and.arrow.up") }
                    if let pdf = files.first(where: { $0.pathExtension == "pdf" }) {
                        Button("PDF előnézete", systemImage: "eye") { preview = pdf }
                    }
                    ForEach(files, id: \.self) { Text($0.lastPathComponent).font(.footnote).foregroundStyle(.secondary) }
                }
            } footer: {
                if rooms.isEmpty { Text("Még nincs exportálható szoba.") }
            }
        }
        .navigationTitle("Exportálás")
        .navigationBarTitleDisplayMode(.inline)
        .quickLookPreview($preview)
        .onChange(of: Choice(formats: formats, paper: paper, scale: scale, dimensions: dimensions, furniture: furniture,
                            theme: theme ?? store.settings.theme)) { files = [] }
        .onAppear {
            if !hasCapture { formats.remove(.usdz) }
            photoBytes = rooms.reduce(0) { $0 + ModelFiles.pictureBytes(ModelFiles.folder(store.directory(projectID), room: $1.id)) }
        }
        .onChange(of: includePhotos) { transfer = nil }
        .onChange(of: project.modified) { transfer = nil }
        .alert("Az exportálás nem sikerült", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("Rendben", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func transferSection(_ project: Project) -> some View {
        Section {
            if photoBytes > 0 {
                Toggle("3D-fotók is (\(ModelFiles.size(photoBytes)))", isOn: $includePhotos).disabled(packing)
            }
            if let transfer {
                ShareLink(item: transfer) { Label("Küldés Macre (AirDrop)", systemImage: "square.and.arrow.up") }
                let bytes = (try? transfer.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                Text("\(transfer.lastPathComponent) · \(ModelFiles.size(bytes))").font(.footnote).foregroundStyle(.secondary)
            } else {
                Button { pack() } label: {
                    if packing { ProgressView("Csomagolás…") } else { Label("Átviteli fájl elkészítése", systemImage: "laptopcomputer.and.arrow.down") }
                }
                .disabled(packing)
            }
        } header: { Text("Átvitel Macre") } footer: {
            Text("Az egész ingatlan egyetlen fájlba kerül, amit AirDroppal átküldhetsz és a Mac-appban megnyithatsz.")
        }
    }

    private func pack() {
        packing = true
        let photos = includePhotos
        Task {
            do {
                let file = try await ProjectTransfer.export(projectID, store: store, includePhotos: photos)
                if photos == includePhotos { transfer = file }
            } catch { self.error = error.localizedDescription }
            packing = false
        }
    }

    private func scaleNotes(_ project: Project) -> String {
        guard let requested = scale else { return "" }
        return project.levels.filter { !$0.rooms.isEmpty }.compactMap { level in
            let layout = LevelLayout(rooms: level.rooms, defaultThickness: store.settings.defaultThickness)
            let fit = PDFExport.fit(layout.bounds.size, paper: paper, requested: requested)
            return fit.matchesRequest ? nil : "\(level.name): 1:\(requested) nem fér el a lapon, 1:\(fit.scale) lesz."
        }
        .joined(separator: "\n")
    }

    private func generate(_ project: Project) {
        var options = PlanRenderer.Options()
        options.dimensions = dimensions; options.furniture = furniture
        options.theme = PlanTheme.named(theme ?? store.settings.theme)
        let exporter = Exporter(project: project, thickness: store.settings.defaultThickness, paper: paper, scale: scale,
                                options: options, directory: store.directory(projectID))
        let wanted = formats
        busy = true
        files = []
        Task {
            do { files = try await exporter.run(wanted) }
            catch { self.error = error.localizedDescription }
            busy = false
        }
    }
}
