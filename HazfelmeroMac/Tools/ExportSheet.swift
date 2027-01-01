import FloorPlanKit
import PDFKit
import SwiftUI

struct ExportSheet: View {
    let projectID: UUID
    @Environment(ProjectStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var formats: Set<ExportFormat> = [.pdf]
    @State private var textured = false
    @State private var paper = PaperSize.a4
    @State private var scale: Int?
    @State private var dimensions = true
    @State private var furniture = true
    /// nil: a beállításokban választott séma.
    @State private var theme: String?
    @State private var previewPNG = false
    @State private var pdf = Data()
    @State private var images: [(name: String, image: NSImage)] = []
    @State private var saved: [URL] = []
    @State private var busy = false
    @State private var error: String?

    private struct Choice: Equatable {
        var project: Project?, paper: PaperSize, scale: Int?, dimensions: Bool, furniture: Bool, theme: String, thickness: Double, png: Bool
    }

    var body: some View {
        if let project = store.project(projectID) {
            content(project)
        } else {
            ContentUnavailableView("Az ingatlan nem található", systemImage: "questionmark.folder")
                .frame(width: 400, height: 260)
                .overlay(alignment: .bottom) { Button("Bezárás") { dismiss() }.keyboardShortcut(.cancelAction).padding() }
        }
    }

    private func content(_ project: Project) -> some View {
        let rooms = project.levels.flatMap(\.rooms)
        let models = rooms.filter { ModelFiles.hasModel(folder($0)) }
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                form(project, hasModel: !models.isEmpty).frame(width: 340)
                Divider()
                preview(project)
            }
            Divider()
            HStack(spacing: 12) {
                if busy { ProgressView().controlSize(.small); Text("Készül…") }
                else if !saved.isEmpty {
                    Label("\(saved.count) fájl mentve", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Button("Megjelenítés a Finderben") { NSWorkspace.shared.activateFileViewerSelecting(saved) }
                } else if rooms.isEmpty {
                    Text("Még nincs exportálható szoba.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Bezárás") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Nyomtatás…", systemImage: "printer") { print() }
                    .keyboardShortcut("p").disabled(rooms.isEmpty || pdf.isEmpty)
                    .help("Az alaprajz PDF-oldalainak nyomtatása")
                Button("Mentés mappába…") { save(project, models: textured ? models : []) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || rooms.isEmpty || (formats.isEmpty && !(textured && !models.isEmpty)))
            }
            .padding(12)
        }
        .frame(minWidth: 940, idealWidth: 1040, minHeight: 600, idealHeight: 680)
        .task(id: Choice(project: project, paper: paper, scale: scale, dimensions: dimensions, furniture: furniture,
                         theme: theme ?? store.settings.theme, thickness: store.settings.defaultThickness, png: previewPNG)) {
            saved = []
            render(project)
        }
        .onChange(of: formats) { saved = [] }
        .onChange(of: textured) { saved = [] }
        .alert("Az exportálás nem sikerült", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("Rendben", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func form(_ project: Project, hasModel: Bool) -> some View {
        Form {
            Section {
                ForEach(ExportFormat.allCases) { f in
                    Toggle(f == .usdz ? "USDZ a javított alaprajzból" : f.rawValue,
                           isOn: Binding(get: { formats.contains(f) }, set: { if $0 { formats.insert(f) } else { formats.remove(f) } }))
                }
                Toggle("Élethű 3D-modell (USDZ)", isOn: $textured).disabled(!hasModel)
            } header: { Text("Formátumok") } footer: {
                Text(hasModel ? "A nyers szkennelés USDZ-je csak a telefonon készíthető el."
                     : "Élethű modell még egy szobához sem készült. A nyers szkennelés USDZ-je csak a telefonon készíthető el.")
                    .font(.caption).foregroundStyle(.secondary)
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
                let notes = scaleNotes(project)
                if !notes.isEmpty { Text(notes).font(.caption).foregroundStyle(.orange) }
            }
            Section("Tartalom (PDF és PNG)") {
                Toggle("Méretek", isOn: $dimensions)
                Toggle("Bútorok", isOn: $furniture)
                Picker("Színséma", selection: Binding(get: { theme ?? store.settings.theme }, set: { theme = $0 })) {
                    ForEach(PlanTheme.all) { Text($0.name).tag($0.id) }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func preview(_ project: Project) -> some View {
        VStack(spacing: 8) {
            Picker("Előnézet", selection: $previewPNG) {
                Text("PDF-lap").tag(false)
                Text("PNG-kép").tag(true)
            }
            .pickerStyle(.segmented).fixedSize().padding(.top, 10)
            if previewPNG {
                ScrollView {
                    ForEach(images, id: \.name) { item in
                        Image(nsImage: item.image).resizable().scaledToFit().padding()
                            .accessibilityLabel("\(item.name) alaprajzának képe")
                    }
                }
            } else {
                PDFPreview(data: pdf).accessibilityLabel("A PDF előnézete")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var options: PlanRenderer.Options {
        var o = PlanRenderer.Options()
        o.dimensions = dimensions; o.furniture = furniture
        o.theme = PlanTheme.named(theme ?? store.settings.theme)
        return o
    }

    private func render(_ project: Project) {
        let t = store.settings.defaultThickness
        pdf = project.levels.contains { !$0.rooms.isEmpty }
            ? PDFExport.make(project, paper: paper, scale: scale, thickness: t, options: options) : Data()
        images = !previewPNG ? [] : project.levels.filter { !$0.rooms.isEmpty }.compactMap { level in
            PDFExport.png(level, thickness: t, options: options, longSide: 1600).flatMap(NSImage.init(data:)).map { (level.name, $0) }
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

    private func folder(_ room: Room) -> URL { ModelFiles.folder(store.directory(projectID), room: room.id) }

    private func save(_ project: Project, models: [Room]) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Mentés ide"
        panel.message = "Válaszd ki a mappát, ahová az exportfájlok kerüljenek."
        guard panel.runModal() == .OK, let target = panel.url else { return }
        let exporter = Exporter(project: project, thickness: store.settings.defaultThickness, paper: paper, scale: scale,
                                options: options, directory: store.directory(projectID))
        let wanted = formats, scaleFallback = store.settings.calibration.scale
        busy = true
        saved = []
        Task {
            do {
                var files = try await exporter.run(wanted)
                for room in models {
                    let folder = folder(room)
                    let name = Exporter.safe("\(project.name) - \(room.name) élethű 3D")
                    files.append(try ModelExport(folder: folder, name: name, scale: ModelFiles.scale(folder, fallback: scaleFallback)).write())
                }
                for file in files { saved.append(try Self.copy(file, into: target)) }
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }

    /// Meglévő fájlt nem ír felül: sorszámot kap az új.
    private static func copy(_ file: URL, into folder: URL) throws -> URL {
        let base = file.deletingPathExtension().lastPathComponent, ext = file.pathExtension
        var url = folder.appending(path: file.lastPathComponent), k = 2
        while FileManager.default.fileExists(atPath: url.path) { url = folder.appending(path: "\(base) \(k).\(ext)"); k += 1 }
        try FileManager.default.copyItem(at: file, to: url)
        return url
    }

    private func print() {
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.topMargin = 0; info.bottomMargin = 0; info.leftMargin = 0; info.rightMargin = 0
        let mm = paper == .a4 ? NSSize(width: 210, height: 297) : NSSize(width: 297, height: 420)
        info.paperSize = NSSize(width: mm.width * 72 / 25.4, height: mm.height * 72 / 25.4)
        // A méretarány csak átméretezés nélkül pontos.
        guard let operation = PDFDocument(data: pdf)?.printOperation(for: info, scalingMode: .pageScaleNone, autoRotate: true) else {
            error = "A nyomtatás nem indítható."
            return
        }
        operation.run()
    }
}

private struct PDFPreview: NSViewRepresentable {
    let data: Data
    final class Coordinator { var data = Data() }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.backgroundColor = .underPageBackgroundColor
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {
        guard context.coordinator.data != data else { return }
        context.coordinator.data = data
        view.document = PDFDocument(data: data)
    }
}
