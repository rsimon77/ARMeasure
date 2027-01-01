import FloorPlanKit
import SwiftUI

struct RoomEditorView: View {
    let projectID: UUID, roomID: UUID
    @Environment(ProjectStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var heightText = ""
    @State private var heightSource = MeasureSource.laser
    @State private var showMeasure = false
    @State private var showDiagonal = false
    @State private var confirmDelete = false
    @State private var showContour = false
    @State private var rejected = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        if let room = store.room(project: projectID, room: roomID) {
            form(room)
        } else {
            ContentUnavailableView("A szoba nem található", systemImage: "questionmark.square.dashed")
        }
    }

    private func form(_ room: Room) -> some View {
        var copy = room
        let checks = Adjustment.apply(to: &copy)
        return Form {
            Section {
                PlanCanvas(rooms: [room], thickness: store.settings.defaultThickness, cornerNumbers: true)
                    .frame(height: 280)
                    .listRowInsets(EdgeInsets())
            }
            Section {
                Button { saveName(); showContour = true } label: {
                    Label("Kontúr szerkesztése", systemImage: "pencil.and.outline").labelStyle(ButtonLabelStyle()).font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } footer: { Text("Beugrások, pillérek, falfülkék pótlása és a sarkok igazítása.") }
            if let found = room.suggestions, !found.isEmpty { suggestionSection(room, found) }
            Section("Szoba") {
                TextField("Név", text: $name)
                    .focused($nameFocused)
                    .onSubmit { saveName() }
                    .accessibilityLabel("Szoba neve")
                LabeledContent("Alapterület", value: Format.area(room.area))
                LabeledContent("Kerület", value: Format.meters(room.perimeter))
                Toggle("Derékszögesítés", isOn: Binding(get: { room.squared }, set: { v in edit { $0.squared = v } }))
            }
            Room3DSection(projectID: projectID, roomID: roomID)
            Section("Belmagasság") {
                LabeledContent(room.heightSource.title, value: Format.precise(room.height))
                DecimalField(title: "Új érték", text: $heightText)
                Picker("Eszköz", selection: $heightSource) {
                    Text(MeasureSource.laser.title).tag(MeasureSource.laser)
                    Text(MeasureSource.tape.title).tag(MeasureSource.tape)
                }
                Button("Beírt érték mentése") {
                    guard let v = Input.length(heightText) else { return }
                    edit { $0.height = v; $0.heightSource = heightSource }
                    heightText = ""
                }
                .disabled(Input.length(heightText) == nil)
                Button("Mérés AR-ral (padló–mennyezet)", systemImage: "arkit") { showMeasure = true }
            }
            Section {
                ForEach(Array(room.walls.enumerated()), id: \.element.id) { i, wall in
                    NavigationLink {
                        WallEditorView(projectID: projectID, roomID: roomID, wallID: wall.id)
                    } label: {
                        HStack {
                            Text("\(i + 1). fal")
                            QualityBadge(wall: wall)
                            Spacer()
                            let measured = room.measurements(forWall: wall.id)
                            if !measured.isEmpty {
                                let bad = measured.contains { m in checks.contains { $0.id == m.id && $0.isSuspicious } }
                                Image(systemName: bad ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                                    .foregroundStyle(bad ? .orange : .blue)
                                    .accessibilityLabel(bad ? "Gyanús mérés" : "Mért fal")
                            }
                            Text(Format.precise(room.wallLength(i))).monospacedDigit()
                        }
                    }
                }
            } header: { Text("Falak") } footer: { Text("Az 1. fal az 1. és a 2. sarok között van, és így tovább.") }
            Section {
                let diagonals = room.measurements.filter { if case .diagonal = $0.target { true } else { false } }
                ForEach(diagonals) { m in
                    VStack(alignment: .leading, spacing: 2) {
                        LabeledContent(room.title(of: m.target), value: Format.precise(m.value))
                        Text(m.source.title).font(.caption).foregroundStyle(.secondary)
                        if let c = checks.first(where: { $0.id == m.id }) { CheckText(check: c) }
                    }
                    .swipeActions {
                        Button("Törlés", role: .destructive) { edit { $0.measurements.removeAll { $0.id == m.id } } }
                    }
                }
                if room.corners.count > 3 {
                    Button("Átló hozzáadása", systemImage: "plus") { showDiagonal = true }
                }
            } header: { Text("Átlók") } footer: { Text("Az átlók a sarkok szögét pontosítják.") }
            Section {
                NavigationLink("Elhelyezés") { PlacementView(projectID: projectID, roomID: roomID) }
                Button("Szoba törlése", role: .destructive) { confirmDelete = true }
            }
        }
        .navigationTitle(room.name)
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .onAppear { name = room.name }
        .onChange(of: nameFocused) { _, focused in if !focused { saveName() } }
        .onDisappear { saveName() }
        .fullScreenCover(isPresented: $showMeasure) {
            ARMeasureView(title: "Belmagasság", initialMode: .planes, onResult: { raw, source in
                let k = store.settings.calibration.scale
                edit { $0.height = raw * k; $0.heightSource = source }
                showMeasure = false
            })
        }
        .fullScreenCover(isPresented: $showContour) { ContourEditorView(projectID: projectID, roomID: roomID) }
        .alert("A részlet nem illeszthető a kontúrba", isPresented: $rejected) {} message: {
            Text("Érvénytelen alakot adna (egymást metsző vagy túl rövid falak). A kontúrszerkesztőben kézzel pótolhatod.")
        }
        .sheet(isPresented: $showDiagonal) { DiagonalSheet(projectID: projectID, roomID: roomID) }
        .confirmationDialog("Törlöd a szobát?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("„\(room.name)” törlése", role: .destructive) { delete(room) }
        } message: { Text("A szoba a méréseivel és a szkennelésével együtt véglegesen törlődik.") }
    }

    private func suggestionSection(_ room: Room, _ found: [DetailSuggestion]) -> some View {
        Section("Felismert részletek") {
            SuggestionPlan(room: room, suggestions: found, selected: Set(found.map(\.id)))
                .frame(height: 200).listRowInsets(EdgeInsets())
            ForEach(Array(found.enumerated()), id: \.element.id) { i, s in
                VStack(alignment: .leading, spacing: 8) {
                    SuggestionText(number: i + 1, suggestion: s)
                    HStack {
                        Button("Elfogadás", systemImage: "checkmark") { accept([s]) }.labelStyle(ButtonLabelStyle()).buttonStyle(.borderedProminent)
                        Button("Elvetés", systemImage: "xmark") { edit { $0.suggestions?.removeAll { $0.id == s.id } } }
                            .buttonStyle(.bordered)
                    }
                }
            }
            if found.filter(\.isCertain).count > 1 {
                Button("Összes biztos elfogadása", systemImage: "checkmark.circle") { accept(found.filter(\.isCertain)) }
            }
        }
    }

    private func accept(_ list: [DetailSuggestion]) {
        var failed = false
        edit { r in for s in list where !r.accept(s) { failed = true } }
        rejected = failed
    }

    private func edit(_ change: (inout Room) -> Void) { store.updateRoom(project: projectID, room: roomID, change) }

    private func saveName() {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !n.isEmpty, store.room(project: projectID, room: roomID) != nil { edit { $0.name = n } }
    }

    private func delete(_ room: Room) {
        store.update(projectID) { p in
            for l in p.levels.indices { p.levels[l].rooms.removeAll { $0.id == roomID } }
        }
        let others = store.project(projectID)?.levels.flatMap(\.rooms) ?? []
        let used = Set(others.flatMap { [$0.captureFile, $0.pointsFile].compactMap { $0 } })
        for file in [room.captureFile, room.pointsFile].compactMap({ $0 }) where !used.contains(file) {
            try? FileManager.default.removeItem(at: store.captureURL(project: projectID, file: file))
        }
        ModelFiles.delete(store.directory(projectID), room: roomID)
        dismiss()
    }
}

/// Figyelmeztetés, ha egy mérés nem illik a többihez.
struct CheckText: View {
    let check: MeasurementCheck
    var body: some View {
        if check.isSuspicious {
            Label("Ellentmond a szkennelésnek vagy a többi mérésnek: mérd újra.", systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.orange)
        }
    }
}

private struct DiagonalSheet: View {
    let projectID: UUID, roomID: UUID
    @Environment(ProjectStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var from = 0
    @State private var to = 2

    var body: some View {
        NavigationStack {
            if let room = store.room(project: projectID, room: roomID) {
                let n = room.corners.count
                let targets = (0..<n).filter { valid(from, $0, n) }
                Form {
                    Section {
                        PlanCanvas(rooms: [room], thickness: store.settings.defaultThickness, cornerNumbers: true, diagonal: (from, to))
                            .frame(height: 260).listRowInsets(EdgeInsets())
                        Picker("Egyik sarok", selection: $from) {
                            ForEach(0..<n, id: \.self) { Text("\($0 + 1). sarok").tag($0) }
                        }
                        Picker("Másik sarok", selection: $to) {
                            ForEach(targets, id: \.self) { Text("\($0 + 1). sarok").tag($0) }
                        }
                        LabeledContent("Jelenlegi hossz", value: Format.precise(length(room.corners[to % n] - room.corners[from % n])))
                    }
                    MeasurementInput { value, source in
                        store.updateRoom(project: projectID, room: roomID) {
                            $0.measurements.append(Measurement(target: .diagonal(min(from, to), max(from, to)), value: value, source: source))
                        }
                        dismiss()
                    }
                }
                .onChange(of: from) { _, f in
                    if !valid(f, to, n), let t = (0..<n).first(where: { valid(f, $0, n) }) { to = t }
                }
                .navigationTitle("Új átló")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Mégse") { dismiss() } }
            }
        }
    }

    /// Nem azonos és nem szomszédos sarkok.
    private func valid(_ a: Int, _ b: Int, _ n: Int) -> Bool { a != b && (a + 1) % n != b && (b + 1) % n != a }
}

/// Beírt (lézer, mérőszalag) vagy AR-mérés; az AR értékét kalibrálva adja vissza.
struct MeasurementInput: View {
    var onAdd: (Double, MeasureSource) -> Void
    @Environment(ProjectStore.self) private var store
    @State private var text = ""
    @State private var source = MeasureSource.laser
    @State private var showMeasure = false

    var body: some View {
        Section {
            Picker("Eszköz", selection: $source) {
                Text(MeasureSource.laser.title).tag(MeasureSource.laser)
                Text(MeasureSource.tape.title).tag(MeasureSource.tape)
            }
            DecimalField(title: "Mért hossz", text: $text)
            Button("Mérés hozzáadása") {
                guard let v = Input.length(text) else { return }
                text = ""
                onAdd(v, source)
            }
            .disabled(Input.length(text) == nil)
            Button("Mérés AR-ral", systemImage: "arkit") { showMeasure = true }
        } header: { Text("Új mérés") } footer: {
            if !text.isEmpty, Input.length(text) == nil { Text("0,05 és 50 m közötti értéket adj meg.").foregroundStyle(.red) }
        }
        .fullScreenCover(isPresented: $showMeasure) {
            ARMeasureView(title: "AR-mérés", initialMode: .planes, onResult: { raw, s in
                showMeasure = false
                onAdd(raw * store.settings.calibration.scale, s)
            })
        }
    }
}
