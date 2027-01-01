import FloorPlanKit
import SwiftUI
import UniformTypeIdentifiers

extension UTType { static let hazfelmero = UTType(exportedAs: "hu.hazfelmero.terv") }

/// Ingatlan csomagolása és betöltése.
@MainActor
enum ProjectTransfer {
    /// Ideiglenes `.hazfelmero` fájlt készít, a fájlnév az ingatlan neve.
    static func export(_ id: UUID, store: ProjectStore, includePhotos: Bool) async throws -> URL {
        guard let project = store.project(id) else { throw CocoaError(.fileNoSuchFile) }
        let folder = store.directory(id)
        let name = Exporter.safe(project.name)
        return try await Task.detached(priority: .userInitiated) {
            let base = FileManager.default.temporaryDirectory.appending(path: "Atvitel", directoryHint: .isDirectory)
            // A korábbi átviteli fájlok nagyok lehetnek.
            try? FileManager.default.removeItem(at: base)
            let directory = base.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appending(path: "\(name).\(ProjectArchive.fileExtension)")
            try ProjectArchive.write(folder: folder, to: file, includePhotos: includePhotos)
            return file
        }.value
    }
}

extension View {
    /// Ha `url` értéket kap, betölti a fájlt; ha az ingatlan már megvan, rákérdez (Csere / Megtartás másolatként / Mégse).
    func importsProject(from url: Binding<URL?>, onDone: @escaping (UUID) -> Void) -> some View {
        modifier(ProjectImporter(url: url, onDone: onDone))
    }
}

private struct ProjectImporter: ViewModifier {
    @Binding var url: URL?
    let onDone: (UUID) -> Void
    @Environment(ProjectStore.self) private var store
    @State private var loading = false
    @State private var conflict: Conflict?
    @State private var error: String?

    private struct Conflict {
        let project: Project, folder: URL, localModified: Date
    }

    func body(content: Content) -> some View {
        content
            .disabled(loading)
            .overlay {
                if loading {
                    ProgressView("Ingatlan betöltése…")
                        .padding(24)
                        .background(.regularMaterial, in: .rect(cornerRadius: 12))
                }
            }
            .alert(conflict.map { "„\($0.project.name)” már megvan" } ?? "",
                   isPresented: Binding(get: { conflict != nil }, set: { if !$0 { conflict = nil } }), presenting: conflict) { c in
                Button("Csere", role: .destructive) { finish(c.project, c.folder, asCopy: false) }
                Button("Megtartás másolatként") { finish(c.project, c.folder, asCopy: true) }
                Button("Mégse", role: .cancel) { try? FileManager.default.removeItem(at: c.folder) }
            } message: { c in Text(comparison(c)) }
            .background {
                // Külön nézeten, hogy a két riasztás ne ütközzön.
                Color.clear.alert("A betöltés nem sikerült", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                    Button("Rendben", role: .cancel) {}
                } message: { Text(error ?? "") }
            }
            .onChange(of: url, initial: true) { next() }
            .onChange(of: loading || conflict != nil) { next() }
    }

    private func comparison(_ c: Conflict) -> String {
        let local = c.localModified, file = c.project.modified
        let style = Date.FormatStyle(date: .abbreviated, time: .standard).locale(Locale(identifier: "hu_HU"))
        let newer = abs(local.timeIntervalSince(file)) < 1 ? "A két változat azonos idejű."
            : file > local ? "A fájlban lévő az újabb." : "Az itt lévő az újabb."
        return """
        Itt módosítva: \(local.formatted(style))
        A fájlban: \(file.formatted(style))
        \(newer)
        Cserénél a fájlban lévő adatok felülírják az ittenieket; a csak itt meglévő fájlok (pl. 3D-fotók) megmaradnak.
        """
    }

    /// A következő várakozó fájl betöltése; egyszerre egy megy.
    private func next() {
        guard let file = url, !loading, conflict == nil else { return }
        url = nil
        loading = true
        let folder = store.newImportFolder()
        Task {
            do {
                let project = try await Task.detached(priority: .userInitiated) { try Self.load(file, into: folder) }.value
                if let local = store.project(project.id) {
                    conflict = Conflict(project: project, folder: folder, localModified: local.modified)
                } else {
                    finish(project, folder, asCopy: false)
                }
            } catch {
                self.error = error.localizedDescription
            }
            loading = false
        }
    }

    private func finish(_ project: Project, _ folder: URL, asCopy: Bool) {
        // A riasztás bezáródása után, hogy egy esetleges hibaüzenet meg tudjon jelenni.
        Task {
            do { onDone(try store.importProject(project, from: folder, asCopy: asCopy)) }
            catch { self.error = error.localizedDescription }
        }
    }

    nonisolated private static func load(_ file: URL, into folder: URL) throws -> Project {
        let scoped = file.startAccessingSecurityScopedResource()
        defer {
            if scoped { file.stopAccessingSecurityScopedResource() }
            removeFromInbox(file)
        }
        // Összehangolt olvasás: az iCloudban lévő fájl előbb letöltődik.
        var result: Result<Project, Error>?
        var coordination: NSError?
        NSFileCoordinator().coordinate(readingItemAt: file, options: .withoutChanges, error: &coordination) { u in
            result = Result { try ProjectArchive.read(u, into: folder) }
        }
        if let result { return try result.get() }
        throw coordination ?? ProjectArchive.Failure.cannotOpen
    }

    /// Az iOS a megnyitott fájlt a Documents/Inbox mappába másolja; betöltés után nem kell.
    nonisolated private static func removeFromInbox(_ file: URL) {
        #if os(iOS)
        let inbox = URL.documentsDirectory.appending(path: "Inbox").resolvingSymlinksInPath()
        if file.deletingLastPathComponent().resolvingSymlinksInPath().path == inbox.path {
            try? FileManager.default.removeItem(at: file)
        }
        #endif
    }
}
