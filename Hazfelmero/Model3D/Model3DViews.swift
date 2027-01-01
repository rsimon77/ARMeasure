import FloorPlanKit
import SwiftUI

/// Az „Élethű 3D-modell” kapcsoló (szkennelés előtt és a beállításokban).
struct Model3DSwitch: View {
    @AppStorage(KeyframeRecorder.key) private var enabled = false

    var body: some View {
        Toggle(isOn: $enabled) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Élethű 3D-modell")
                Text("Fényképek a telefonon maradnak; több tárhely (kb. 100–200 MB/szoba) és hosszabb feldolgozás.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Szkennelés közbeni állapotjelző; koppintásra be- és kikapcsolható.
struct KeyframeStatusView: View {
    let recorder: KeyframeRecorder
    @AppStorage(KeyframeRecorder.key) private var enabled = false

    var body: some View {
        VStack(spacing: 4) {
            Button { enabled.toggle() } label: {
                Label(enabled ? "3D-fotók: \(recorder.count) · \(recorder.hint)" : "Élethű 3D-modell: ki",
                      systemImage: enabled ? "camera.fill" : "camera")
                    .font(.footnote.monospacedDigit())
                    .padding(8).background(.regularMaterial, in: .capsule)
            }
            .buttonStyle(.plain)
            .accessibilityHint(enabled ? "Koppintásra kikapcsolja a képmentést" : "Koppintásra bekapcsolja a képmentést")
            if enabled, let p = recorder.problem {
                Text(p).font(.caption).multilineTextAlignment(.center)
                    .padding(8).background(.orange, in: .rect(cornerRadius: 10)).foregroundStyle(.black)
            }
        }
    }
}

/// A szobaszerkesztő „3D-modell” szakasza.
struct Room3DSection: View {
    let projectID: UUID, roomID: UUID
    @Environment(ProjectStore.self) private var store
    @AppStorage("modell3d.minoseg") private var quality = ReconstructionQuality.fine
    @State private var state = DiskState()
    @State private var showWalk = false
    @State private var confirmPictures = false
    @State private var confirmModel = false
    @State private var error: String?
    private let builder = ModelBuildController.shared

    private struct DiskState: Equatable { var frames = 0, pictures = 0, model = 0, hasModel = false }

    private var folder: URL { ModelFiles.folder(store.directory(projectID), room: roomID) }

    var body: some View {
        Section {
            if let job = builder.job, job.room == roomID {
                ProgressView(value: job.progress) { Text(job.step) } currentValueLabel: {
                    Text(job.progress, format: .percent.precision(.fractionLength(0)))
                }
                Button("Megszakítás", role: .destructive) { builder.cancel() }.disabled(job.cancelling)
            } else {
                if state.hasModel {
                    Button("Bejárás", systemImage: "figure.walk") { showWalk = true }.font(.headline)
                    if let room = store.room(project: projectID, room: roomID) {
                        ShareLink(item: ModelExport(folder: folder, name: room.name, scale: scale),
                                  preview: SharePreview("\(room.name) – 3D-modell")) {
                            Label("Megosztás (USDZ)", systemImage: "square.and.arrow.up")
                        }
                    }
                    LabeledContent("Modell mérete", value: ModelFiles.size(state.model))
                }
                if state.frames > 0 {
                    LabeledContent("Forrásképek", value: "\(state.frames) kép · \(ModelFiles.size(state.pictures))")
                    Picker("Minőség", selection: $quality) {
                        Text("Gyors").tag(ReconstructionQuality.fast)
                        Text("Finom").tag(ReconstructionQuality.fine)
                    }
                    Button(state.hasModel ? "Modell újraépítése" : "3D-modell építése", systemImage: "cube") { build() }
                        .disabled(builder.job != nil)
                    if builder.job != nil { Text("Egy másik szoba modellje épül; várd meg, amíg elkészül.").font(.caption) }
                    if state.hasModel { Button("Forrásképek törlése", role: .destructive) { confirmPictures = true } }
                } else if !state.hasModel {
                    Text("Ehhez a szobához nincsenek fényképek. Kapcsold be az alábbi kapcsolót, majd szkenneld be újra a szobát.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Model3DSwitch()
                }
                if state.hasModel { Button("3D-modell törlése", role: .destructive) { confirmModel = true } }
                if let m = builder.messages[roomID] ?? error {
                    Label(m, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.orange)
                }
            }
        } header: { Text("3D-modell") } footer: {
            if builder.job?.room == roomID {
                Text("Hagyd nyitva az appot: ha háttérbe kerül, a feldolgozás megszakad, és elölről kell kezdeni. A szobaképernyőt elhagyhatod.")
            } else if state.frames > 0, !state.hasModel {
                Text("A feldolgozás néhány percig tart; közben az appnak nyitva kell maradnia.")
            }
        }
        .onAppear { refresh() }
        .onChange(of: builder.job?.room) { refresh() }
        .fullScreenCover(isPresented: $showWalk) {
            if let content = walkContent() { WalkthroughView(content: content) }
        }
        .confirmationDialog("Törlöd a forrásképeket?", isPresented: $confirmPictures, titleVisibility: .visible) {
            Button("Képek törlése", role: .destructive) { remove { try ModelFiles.deletePictures(folder) } }
        } message: { Text("A kész modell megmarad, de a képek nélkül nem lehet újraépíteni.") }
        .confirmationDialog("Törlöd a 3D-modellt?", isPresented: $confirmModel, titleVisibility: .visible) {
            Button("Modell törlése", role: .destructive) {
                remove {
                    for name in [ModelFiles.model, ModelFiles.names] where FileManager.default.fileExists(atPath: folder.appending(path: name).path) {
                        try FileManager.default.removeItem(at: folder.appending(path: name))
                    }
                }
            }
        } message: {
            Text(state.frames > 0 ? "A forrásképek megmaradnak, a modell újraépíthető." : "A forrásképek már nincsenek meg, ezért csak új szkenneléssel készíthető el újra.")
        }
    }

    private var scale: Double { ModelFiles.scale(folder, fallback: store.settings.calibration.scale) }

    private func refresh() {
        let f = folder
        state = DiskState(frames: ModelFiles.frames(f).count, pictures: ModelFiles.pictureBytes(f),
                          model: ModelFiles.modelBytes(f), hasModel: ModelFiles.hasModel(f))
    }

    private func remove(_ action: () throws -> Void) {
        do { try action(); error = nil } catch { self.error = "A törlés nem sikerült: \(error.localizedDescription)" }
        refresh()
    }

    private func capture(_ room: Room) -> URL? { room.captureFile.map { store.captureURL(project: projectID, file: $0) } }

    private func build() {
        guard let room = store.room(project: projectID, room: roomID) else { return }
        error = nil
        builder.start(folder: folder, room: room, capture: capture(room), quality: quality, scale: store.settings.calibration.scale)
    }

    private func walkContent() -> WalkContent? {
        guard let project = store.project(projectID), let room = store.room(project: projectID, room: roomID) else { return nil }
        let file = folder.appending(path: ModelFiles.model), k = scale
        return WalkContent(title: "\(project.name) · \(room.name)", room: room, scale: k,
                           bottoms: ModelFiles.bottoms(room.furniture, capture: capture(room), scale: k),
                           names: ModelFiles.refinedNames(folder).filter { id, _ in
                               // A kézzel átnevezett tárgy neve marad.
                               room.furniture.contains { $0.id == id && ObjectNamer.map[$0.name] != nil }
                           },
                           mesh: {
                               guard let mesh = TexturedMesh(data: try Data(contentsOf: file, options: .mappedIfSafe)) else {
                                   throw BuildError("A modellfájl sérült; építsd újra.")
                               }
                               return mesh
                           },
                           rename: { [store] id, name in
                               store.updateRoom(project: projectID, room: roomID) { r in
                                   if let i = r.furniture.firstIndex(where: { $0.id == id }) { r.furniture[i].name = name }
                               }
                           })
    }
}
