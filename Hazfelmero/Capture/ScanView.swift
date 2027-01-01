import ARKit
import FloorPlanKit
import RoomPlan
import SwiftUI

struct ScanView: View {
    let projectID: UUID, levelID: UUID
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if RoomCaptureSession.isSupported {
            CameraGate { ScanScreen(projectID: projectID, levelID: levelID) }
        } else {
            ContentUnavailableView {
                Label("A szkennelés itt nem érhető el", systemImage: "viewfinder.trianglebadge.exclamationmark")
            } description: {
                Text("LiDAR-szenzoros iPhone kell hozzá (a szimulátorban nem működik).")
            } actions: {
                Button("Bezárás") { dismiss() }.buttonStyle(.borderedProminent)
            }
        }
    }
}

private struct CaptureViewHost: UIViewRepresentable {
    let view: RoomCaptureView
    func makeUIView(context: Context) -> RoomCaptureView { view }
    func updateUIView(_ uiView: RoomCaptureView, context: Context) {}
}

private struct CameraPreview: UIViewRepresentable {
    let session: ARSession
    func makeUIView(context: Context) -> ARSCNView {
        let v = ARSCNView()
        v.session = session
        return v
    }
    func updateUIView(_ uiView: ARSCNView, context: Context) {}
}

private struct ScanScreen: View {
    let projectID: UUID, levelID: UUID
    @Environment(\.dismiss) private var dismiss
    @Environment(ProjectStore.self) private var store
    @State private var model = ScanModel()
    @State private var confirmClose = false
    @State private var confirmRescan = false
    @State private var showHint = true
    /// Minden újramegjelenítés újraindítja az elhalványítás időzítőjét.
    @State private var hintRound = 0
    @State private var listHeight: CGFloat = 0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch model.phase {
            case .loading: ProgressView()
            case .start: start
            case .relocalizing: relocalizing
            case .scanning, .processing, .review:
                CaptureViewHost(view: model.captureView).ignoresSafeArea()
                if model.phase == .scanning { scanning }
                if model.phase == .processing {
                    ProgressView("Feldolgozás és LiDAR-finomítás…").padding().background(.regularMaterial, in: .rect(cornerRadius: 16))
                }
                if model.phase == .review { review }
            case .failed: failed
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            model.begin(store: store, projectID: projectID, levelID: levelID)
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            model.shutdown()
        }
        .onChange(of: model.closeRequested) { dismiss() }
        .confirmationDialog("Elveted a mostani szkennelést?", isPresented: $confirmClose, titleVisibility: .visible) {
            Button("Elvetés és bezárás", role: .destructive) { dismiss() }
            Button("Mégse", role: .cancel) {}
        }
        .alert("Figyelem", isPresented: Binding(get: { model.warning != nil }, set: { if !$0 { model.warning = nil } })) {
            // `.loading` fázisban a mentés már megtörtént, csak a hibát kellett megmutatni.
            Button("Rendben") { if model.phase == .loading { dismiss() } }
        } message: {
            Text(model.warning ?? "")
        }
    }

    private var closeButton: some View {
        Button("Mégse", systemImage: "xmark") {
            if [.scanning, .processing, .review].contains(model.phase) { confirmClose = true } else { dismiss() }
        }
        .buttonStyle(.bordered)
        .tint(.white)
        .disabled(model.saving)
    }

    private var start: some View {
        VStack(spacing: 16) {
            HStack { closeButton; Spacer() }
            Spacer()
            placeLabel.foregroundStyle(.primary)
            Text("Honnan folytatod?").font(.title2.bold())
            Text("Ha a korábbi helyről folytatod, az új szobák maguktól a helyükre kerülnek az alaprajzon.")
                .multilineTextAlignment(.center)
            Button("Folytatás a korábbi helyről") { model.resume() }.buttonStyle(.borderedProminent)
            Button("Új kezdőpont") { model.newOrigin() }.buttonStyle(.bordered)
            Spacer()
        }
        .controlSize(.large)
        .foregroundStyle(.white)
        .padding()
    }

    private var relocalizing: some View {
        ZStack {
            CameraPreview(session: model.arSession).ignoresSafeArea()
            VStack(spacing: 12) {
                HStack { closeButton; Spacer(); placeLabel }
                Spacer()
                VStack(spacing: 12) {
                    ProgressView()
                    Text(model.trackingHint).multilineTextAlignment(.center)
                    Text("Mozgasd lassan a telefont; a szkennelés magától elindul, ha felismerte a helyet.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Inkább új kezdőpont") { model.newOrigin() }.buttonStyle(.bordered)
                }
                .padding()
                .background(.regularMaterial, in: .rect(cornerRadius: 16))
            }
            .padding()
        }
    }

    /// Melyik ingatlan melyik szintjére kerül a szoba.
    private var place: String {
        let project = store.project(projectID)
        let level = project?.levels.first { $0.id == levelID }
        return [project?.name, level?.name].compactMap { $0 }.joined(separator: " › ")
    }

    private var placeLabel: some View {
        Text(place).font(.subheadline.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.regularMaterial, in: .capsule)
            .accessibilityLabel("Ide kerül a szoba: \(place)")
    }

    private var scanning: some View {
        VStack(spacing: 8) {
            HStack {
                closeButton
                Spacer()
                Label("\(model.sampler.sampleCount.formatted()) LiDAR-pont", systemImage: "dot.radiowaves.left.and.right")
                    .font(.footnote.monospacedDigit())
                    .padding(8).background(.regularMaterial, in: .capsule)
                Button("Tanácsok", systemImage: "info") { showHint.toggle(); hintRound += 1 }
                    .labelStyle(.iconOnly).buttonStyle(.bordered).buttonBorderShape(.circle).tint(.white)
            }
            placeLabel
            KeyframeStatusView(recorder: model.recorder)
            if let text = model.instruction {
                Text(text).font(.headline).padding(10).background(.yellow, in: .capsule).foregroundStyle(.black)
            }
            if showHint {
                Text("Haladj lassan, 1–2 m-re a falaktól, és minden falat mutass meg a padlótól a mennyezetig. A fülkéken, beugrásokon és pilléreken tartsd rajta a kamerát egy pillanatig, két irányból is. A fehér vonalak csak durva előnézetet adnak: a finom részleteket a végén számolja ki az app. Az ajtókat csukd be.")
                    .font(.footnote).multilineTextAlignment(.center)
                    .padding(10).background(.regularMaterial, in: .rect(cornerRadius: 12))
                    .transition(.opacity)
            }
            Spacer()
            // Az alsó középső rész a RoomPlan élő 3D-modelljéé.
            HStack {
                Spacer()
                Button("Kész", systemImage: "checkmark") { model.finishScan() }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .accessibilityLabel("Szoba kész")
            }
        }
        .padding()
        .animation(.easeInOut, value: showHint)
        .task(id: hintRound) {
            guard showHint else { return }
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { showHint = false }
        }
        .onAppear { showHint = true; hintRound += 1 }
    }

    private var review: some View {
        GeometryReader { geo in
            VStack {
                HStack { closeButton; Spacer(); placeLabel }
                Spacer(minLength: 8)
                if let result = model.result {
                    reviewCard(result, listLimit: max(120, geo.size.height * 0.42))
                }
            }
            .padding()
        }
    }

    private func reviewCard(_ result: ScanModel.Result, listLimit: CGFloat) -> some View {
        let room = result.room
        let grades = room.walls.filter { !$0.isVirtual }.map { $0.quality?.grade ?? .weak }
        func count(_ g: WallQuality.Grade) -> Int { grades.filter { $0 == g }.count }
        return VStack(spacing: 10) {
            TextField("Szoba neve", text: $model.name).textFieldStyle(.roundedBorder).font(.headline)
            ScrollView {
                VStack(spacing: 10) {
                    LabeledContent("Alapterület", value: Format.area(room.area))
                    LabeledContent("Belmagasság", value: Format.precise(room.height))
                    LabeledContent("Falak", value: "\(count(.good)) jó · \(count(.medium)) közepes · \(count(.weak)) gyenge")
                    if !result.hasDepth {
                        Label("Nem gyűlt mélységadat: csak RoomPlan-pontosság.", systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                    if model.isNewPlacement {
                        Text("Új kezdőpontból készült: az alaprajzon tedd a helyére az „Elhelyezés” funkcióval.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if let found = room.suggestions, !found.isEmpty {
                        SuggestionPicker(room: room, suggestions: found, selected: $model.selected)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(listHeight, listLimit))
            Button { model.save(thenClose: false) } label: { Text("Mentés és következő szoba").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent)
            Button { model.save(thenClose: true) } label: { Text("Mentés és befejezés").frame(maxWidth: .infinity) }
                .buttonStyle(.bordered)
            Button("Újraszkennelés", role: .destructive) { confirmRescan = true }
        }
        .disabled(model.saving)
        .overlay { if model.saving { ProgressView("Mentés…").padding().background(.thickMaterial, in: .rect(cornerRadius: 12)) } }
        .padding()
        .background(.regularMaterial, in: .rect(cornerRadius: 20))
        .confirmationDialog("Elveted ezt az eredményt?", isPresented: $confirmRescan, titleVisibility: .visible) {
            Button("Elvetés és újraszkennelés", role: .destructive) { model.startScan() }
            Button("Mégse", role: .cancel) {}
        }
    }

    private var failed: some View {
        ContentUnavailableView {
            Label("Nem sikerült", systemImage: "exclamationmark.triangle")
        } description: {
            Text(model.failure)
        } actions: {
            Button("Újraszkennelés") { model.startScan() }.buttonStyle(.borderedProminent)
            Button("Bezárás") { dismiss() }
        }
        .environment(\.colorScheme, .dark)
    }
}
