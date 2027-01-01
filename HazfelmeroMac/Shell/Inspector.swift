import FloorPlanKit
import SwiftUI

/// A Foundation is ad Measurement típust.
private typealias Measurement = FloorPlanKit.Measurement

/// Jobb oldali panel: a kijelölt szoba és fal, különben a szint és az ingatlan összesítője.
struct Inspector: View {
    @Environment(Workspace.self) private var workspace
    @Environment(ProjectStore.self) private var store

    var body: some View {
        if let project = workspace.project {
            Form {
                if let room = workspace.room {
                    if let wall = workspace.wallID, let i = room.wallIndex(wall) {
                        WallSections(projectID: project.id, room: room, index: i).id(wall)
                    }
                    RoomSections(projectID: project.id, room: room).id(room.id)
                } else {
                    SummarySections(project: project)
                }
            }
            .formStyle(.grouped)
        } else {
            ContentUnavailableView("Nincs kijelölés", systemImage: "sidebar.trailing")
        }
    }
}

// MARK: Összesítő

private struct SummarySections: View {
    let project: Project
    @Environment(Workspace.self) private var workspace
    @Environment(ProjectStore.self) private var store

    var body: some View {
        if let level = workspace.shownLevel {
            Section("Szint: \(level.name)") {
                LabeledContent("Alapterület", value: Format.area(level.area))
                LabeledContent("Szobák", value: "\(level.rooms.count)")
                ForEach(level.rooms) { r in
                    Button { workspace.select(project: project.id, level: level.id, room: r.id) } label: {
                        LabeledContent(r.name, value: Format.area(r.area)).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        Section("Ingatlan") {
            CommitField(title: "Név", value: project.name, error: "A név nem lehet üres") { s in
                let n = s.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !n.isEmpty else { return false }
                workspace.edit("Ingatlan átnevezése", project: project.id) { $0.name = n }
                return true
            }
            .id(project.id)
            Picker("Típus", selection: Binding(get: { project.kind }, set: { v in workspace.edit("Ingatlan típusa", project: project.id) { $0.kind = v } })) {
                if project.kind == nil { Text("Nincs megadva").tag(PropertyKind?.none) }
                ForEach(PropertyKind.allCases, id: \.self) { Text($0.title).tag(PropertyKind?.some($0)) }
            }
            LabeledContent("Alapterület", value: Format.area(project.levels.reduce(0) { $0 + $1.area }))
            LabeledContent("Szintek", value: "\(project.levels.count)")
            LabeledContent("Szobák", value: "\(project.levels.reduce(0) { $0 + $1.rooms.count })")
            LabeledContent("Módosítva", value: project.modified.formatted(.dateTime.year().month().day().hour().minute().locale(Locale(identifier: "hu_HU"))))
        }
    }
}

// MARK: Szoba

private struct RoomSections: View {
    let projectID: UUID
    let room: Room
    @Environment(Workspace.self) private var workspace
    @State private var rejected = false

    private func edit(_ name: String, _ change: (inout Room) -> Void) {
        workspace.editRoom(name, project: projectID, room: room.id, change)
    }

    var body: some View {
        var copy = room
        let checks = Adjustment.apply(to: &copy)
        Section("Szoba") {
            CommitField(title: "Név", value: room.name, error: "A név nem lehet üres") { s in
                let n = s.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !n.isEmpty else { return false }
                edit("Szoba átnevezése") { $0.name = n }
                return true
            }
            LabeledContent("Alapterület", value: Format.area(room.area))
            LabeledContent("Kerület", value: Format.meters(room.perimeter))
            CommitField(title: "Belmagasság", value: Input.string(room.height), unit: "m", error: "0,05 és 50 m közötti értéket adj meg") { s in
                guard let v = Input.length(s) else { return false }
                // Kézzel átírt érték: ha eddig nem volt kézi mérés, lézeresnek vesszük.
                edit("Belmagasság") { $0.height = v; if ![.laser, .tape].contains($0.heightSource) { $0.heightSource = .laser } }
                return true
            }
            Picker("Forrás", selection: Binding(get: { room.heightSource }, set: { v in edit("Belmagasság forrása") { $0.heightSource = v } })) {
                ForEach(sources(room.heightSource), id: \.self) { Text($0.title).tag($0) }
            }
            Toggle("Derékszögesítés", isOn: Binding(get: { room.squared }, set: { v in edit("Derékszögesítés") { $0.squared = v } }))
        }
        if workspace.tab == .plan { PlacementSection(room: room) }
        if let found = room.suggestions, !found.isEmpty { suggestions(found) }
        walls(checks)
        MeasurementSection(projectID: projectID, room: room, checks: checks)
        Section {
            Button("Szoba törlése…", role: .destructive) { confirmDelete = true }
                .confirmationDialog("Törlöd a(z) „\(room.name)” szobát?", isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("Törlés", role: .destructive) { workspace.deleteRoom(room.id, project: projectID) }
                } message: { Text("A szoba a méréseivel és a szkennelésével együtt véglegesen törlődik. Ez nem vonható vissza.") }
        }
    }
    @State private var confirmDelete = false

    private func walls(_ checks: [MeasurementCheck]) -> some View {
        Section("Falak") {
            ForEach(Array(room.walls.enumerated()), id: \.element.id) { i, wall in
                Button { workspace.wallID = workspace.wallID == wall.id ? nil : wall.id } label: {
                    HStack {
                        Image(systemName: workspace.wallID == wall.id ? "checkmark.circle.fill" : "circle").foregroundStyle(.tint)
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
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(workspace.wallID == wall.id ? .isSelected : [])
            }
        }
    }

    private func suggestions(_ found: [DetailSuggestion]) -> some View {
        Section("Felismert részletek") {
            SuggestionPlan(room: room, suggestions: found, selected: Set(found.map(\.id)))
                .frame(height: 180)
            ForEach(Array(found.enumerated()), id: \.element.id) { i, s in
                VStack(alignment: .leading, spacing: 6) {
                    SuggestionText(number: i + 1, suggestion: s)
                    HStack {
                        Button("Elfogadás") { accept([s]) }
                        Button("Elvetés") { edit("Javaslat elvetése") { $0.suggestions?.removeAll { $0.id == s.id } } }
                    }
                }
            }
            if found.filter(\.isCertain).count > 1 {
                Button("Összes biztos elfogadása") { accept(found.filter(\.isCertain)) }
            }
        }
        .alert("A részlet nem illeszthető a kontúrba", isPresented: $rejected) {} message: {
            Text("Érvénytelen alakot adna (egymást metsző vagy túl rövid falak). A Kontúr lapon kézzel pótolhatod.")
        }
    }

    private func accept(_ list: [DetailSuggestion]) {
        var failed = false
        edit("Részlet elfogadása") { r in for s in list where !r.accept(s) { failed = true } }
        rejected = failed
    }
}

/// A kézi mérés lehetséges forrásai; a meglévő érték forrása is választható marad.
private func sources(_ current: MeasureSource) -> [MeasureSource] {
    [.laser, .tape].contains(current) ? [.laser, .tape] : [current, .laser, .tape]
}

private struct PlacementSection: View {
    let room: Room
    @Environment(Workspace.self) private var workspace

    var body: some View {
        @Bindable var workspace = workspace
        let siblings = room.originID != nil && (workspace.project?.levels.flatMap(\.rooms).contains { $0.id != room.id && $0.originID == room.originID } ?? false)
        Section("Elhelyezés") {
            Toggle("Mozgatás a terven", isOn: $workspace.placing)
            if workspace.placing {
                if siblings { Toggle("Az együtt szkennelt szobákkal együtt", isOn: $workspace.placeTogether) }
                CommitField(title: "Forgatás ennyivel", value: "0", unit: "°", error: "−360 és 360 közötti fokot adj meg") { s in
                    let t = s.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-").filter { !$0.isWhitespace }
                    guard let v = Double(t), abs(v) <= 360 else { return false }
                    turn(v)
                    return true
                }
                // Forgatás után a mező visszaáll 0-ra.
                .id(room.placement.angle)
                HStack {
                    Button("−90°") { turn(-90) }
                    Button("−1°") { turn(-1) }
                    Button("+1°") { turn(1) }
                    Button("+90°") { turn(90) }
                }
                .help("Pozitív irány: az óramutató járása szerint")
            }
        }
    }

    private func turn(_ degrees: Double) {
        guard degrees != 0 else { return }
        let center = room.placement.apply(Bounds2(room.corners).center)
        workspace.move(room: room.id, by: .rotation(degrees * .pi / 180, around: center), name: "Szoba forgatása")
    }
}

// MARK: Mérések

private struct MeasurementSection: View {
    let projectID: UUID
    let room: Room
    let checks: [MeasurementCheck]
    @Environment(Workspace.self) private var workspace
    @State private var target: Measurement.Target?
    @State private var text = ""
    @State private var source = MeasureSource.laser

    private func edit(_ name: String, _ change: (inout Room) -> Void) {
        workspace.editRoom(name, project: projectID, room: room.id, change)
    }

    /// Falak, majd a nem szomszédos sarkok közti átlók.
    private var targets: [Measurement.Target] {
        let n = room.corners.count
        return room.walls.map { .wall($0.id) } + (0..<n).flatMap { a in
            (a + 2..<max(n, a + 2)).filter { b in !(a == 0 && b == n - 1) }.map { .diagonal(a, $0) }
        }
    }

    var body: some View {
        Section {
            ForEach(room.measurements) { m in row(m) }
            if room.measurements.isEmpty { Text("Még nincs mérés.").foregroundStyle(.secondary) }
        } header: { Text("Mérések") } footer: {
            Text("Több mérést a pontosságuk szerint súlyozva átlagol. Az átlók a sarkok szögét pontosítják.")
        }
        Section("Új mérés") {
            Picker("Mit", selection: Binding(get: { selected }, set: { target = $0 })) {
                ForEach(targets, id: \.self) { Text(title($0)).tag($0) }
            }
            LabeledContent("Jelenleg", value: Format.precise(length(selected)))
            Picker("Eszköz", selection: $source) {
                ForEach([MeasureSource.laser, .tape], id: \.self) { Text($0.title).tag($0) }
            }
            LabeledContent("Mért hossz") {
                HStack(spacing: 4) {
                    TextField("Mért hossz", text: $text, prompt: Text("0,000"))
                        .labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
                        .onSubmit(add)
                    Text("m").foregroundStyle(.secondary)
                }
            }
            if !text.isEmpty, Input.length(text) == nil {
                Text("0,05 és 50 m közötti értéket adj meg.").font(.caption).foregroundStyle(.red)
            }
            Button("Mérés hozzáadása", action: add).disabled(Input.length(text) == nil)
        }
    }

    /// Alapból a kijelölt fal.
    private var selected: Measurement.Target {
        if let target, targets.contains(target) { return target }
        return .wall(workspace.wallID ?? room.walls[0].id)
    }

    private func title(_ t: Measurement.Target) -> String { room.title(of: t) }

    private func length(_ t: Measurement.Target) -> Double {
        switch t {
        case .wall(let id): room.wallIndex(id).map(room.wallLength) ?? 0
        case .diagonal(let a, let b): max(a, b) < room.corners.count ? FloorPlanKit.length(room.corners[b] - room.corners[a]) : 0
        }
    }

    private func add() {
        guard let v = Input.length(text) else { return }
        let m = Measurement(target: selected, value: v, source: source)
        text = ""
        edit("Mérés hozzáadása") { $0.measurements.append(m) }
    }

    private func row(_ m: Measurement) -> some View {
        let check = checks.first { $0.id == m.id }
        return VStack(alignment: .leading, spacing: 4) {
            CommitField(title: title(m.target), value: Input.string(m.value), unit: "m", error: "0,05 és 50 m közötti értéket adj meg") { s in
                guard let v = Input.length(s) else { return false }
                edit("Mérés módosítása") { r in
                    if let k = r.measurements.firstIndex(where: { $0.id == m.id }) { r.measurements[k].value = v }
                }
                return true
            }
            HStack {
                Picker("Eszköz", selection: Binding(get: { m.source }, set: { v in
                    edit("Mérés eszköze") { r in
                        if let k = r.measurements.firstIndex(where: { $0.id == m.id }) { r.measurements[k].source = v }
                    }
                })) {
                    ForEach(sources(m.source), id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().controlSize(.small).fixedSize()
                Spacer()
                Button("Mérés törlése", systemImage: "trash") { edit("Mérés törlése") { $0.measurements.removeAll { $0.id == m.id } } }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("Mérés törlése")
            }
            if let check {
                Text("Eltérés a szkenneléstől: \(Change.millimeters(check.deviation)) · maradék hiba: \(Change.millimeters(check.residual))")
                    .font(.caption).foregroundStyle(.secondary)
                if check.isSuspicious {
                    Label("Ellentmond a szkennelésnek vagy a többi mérésnek: mérd újra.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }
}

// MARK: Fal

private struct WallSections: View {
    let projectID: UUID
    let room: Room
    let index: Int
    @Environment(Workspace.self) private var workspace
    @Environment(ProjectStore.self) private var store
    @State private var expanded: Set<UUID> = []

    private var wall: Wall { room.walls[index] }
    private var length: Double { room.wallLength(index) }

    private func edit(_ name: String, _ change: (inout Room) -> Void) {
        workspace.editRoom(name, project: projectID, room: room.id, change)
    }

    var body: some View {
        Section {
            LabeledContent("Hossz") {
                Text("\(Format.precise(room.scannedWallLength(index))) → \(Format.precise(length))").monospacedDigit()
            }
            .help("Szkennelt → jelenlegi hossz")
            LabeledContent("Változás", value: Change.millimeters(length - room.scannedWallLength(index)))
            thickness
            LabeledContent("Besorolás") { QualityBadge(wall: wall) }
            if let q = wall.quality {
                LabeledContent("Mélységpontok", value: "\(q.points)")
                LabeledContent("Szórás", value: "\(Format.number(q.rms * 1000, 1)) mm")
                LabeledContent("Lefedettség", value: "\(Format.number(q.coverage * 100, 0))%")
                Text(explanation(q)).font(.caption).foregroundStyle(.secondary)
            } else {
                Text(wall.isVirtual ? "Ezt a falat a szkenner nem látta, csak a szoba lezárásához került be. Mérd meg kézzel."
                     : "Ehhez a falhoz nincs elég LiDAR-adat. A pontossághoz érdemes kézzel megmérni.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            HStack {
                Text("\(index + 1). fal")
                Spacer()
                Button("Fal kijelölésének törlése", systemImage: "xmark.circle") { workspace.wallID = nil }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
            }
        }
        openings
    }

    @ViewBuilder private var thickness: some View {
        let edge = LevelLayout(rooms: workspace.shownLevel?.rooms ?? [room], defaultThickness: store.settings.defaultThickness)
            .rooms.first { $0.room.id == room.id }?.edges.first { $0.wallID == wall.id }
        if let edge, edge.thicknessMeasured {
            LabeledContent("Vastagság", value: "\(Format.number(edge.thickness * 100, 1)) cm (a szomszéd szobából)")
        } else {
            CommitField(title: "Alapvastagság", value: Format.number(store.settings.defaultThickness * 100, 1), unit: "cm",
                        error: "1 és 60 cm közötti értéket adj meg") { s in
                guard let v = Format.parse(s), (1...60).contains(v) else { return false }
                store.settings.defaultThickness = v / 100
                return true
            }
            .help("Minden olyan falra érvényes, amelynek a vastagsága nem mérhető a szomszéd szobából")
        }
    }

    private var openings: some View {
        let list = room.openings.filter { $0.wallID == wall.id }
        return Section("Nyílások és falfülkék") {
            ForEach(list) { o in
                DisclosureGroup(isExpanded: Binding(get: { expanded.contains(o.id) }, set: { if $0 { expanded.insert(o.id) } else { expanded.remove(o.id) } })) {
                    fields(o)
                } label: {
                    LabeledContent(o.kind.title, value: "\(Format.meters(o.width)) × \(Format.meters(o.height))")
                }
            }
            if list.isEmpty { Text("Ezen a falon nincs nyílás.").foregroundStyle(.secondary) }
            Menu("Hozzáadás") {
                ForEach(Opening.Kind.allCases, id: \.self) { kind in Button(kind.title) { add(kind) } }
            }
            .fixedSize()
        }
    }

    private func add(_ kind: Opening.Kind) {
        let new: Opening = switch kind {
        case .door: Opening(kind: kind, wallID: wall.id, position: 0.5, width: min(0.9, length), height: 2.1)
        case .window: Opening(kind: kind, wallID: wall.id, position: 0.5, width: min(1.2, length), height: 1.2, sill: 0.9)
        case .opening: Opening(kind: kind, wallID: wall.id, position: 0.5, width: min(1.2, length), height: 2.1)
        case .niche: Opening(kind: kind, wallID: wall.id, position: 0.5, width: min(0.6, length), height: 0.6, sill: 1, depth: 0.15)
        }
        expanded.insert(new.id)
        edit("Nyílás hozzáadása") { $0.openings.append(new) }
    }

    private func change(_ id: UUID, _ change: (inout Opening) -> Void) {
        edit("Nyílás módosítása") { r in
            if let k = r.openings.firstIndex(where: { $0.id == id }) { change(&r.openings[k]) }
        }
    }

    /// A nyílás bal szélének távolsága a fal elejétől.
    private func distance(_ o: Opening) -> Double { max(0, o.position * length - o.width / 2) }

    @ViewBuilder private func fields(_ o: Opening) -> some View {
        let fits = "A nyílásnak el kell férnie a \(Format.precise(length)) hosszú falon"
        Picker("Típus", selection: Binding(get: { o.kind }, set: { v in change(o.id) { $0.kind = v; $0.depth = v == .niche ? $0.depth ?? 0.15 : nil } })) {
            ForEach(Opening.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        CommitField(title: "Szélesség", value: Input.string(o.width), unit: "m", error: fits) { s in
            // A bal szél marad a helyén.
            let d = distance(o)
            guard let w = Input.length(s), d + w <= length + 0.002 else { return false }
            change(o.id) { $0.width = w; $0.position = min(1, (d + w / 2) / length) }
            return true
        }
        CommitField(title: "Magasság", value: Input.string(o.height), unit: "m") { s in
            guard let v = Input.length(s) else { return false }
            change(o.id) { $0.height = v }
            return true
        }
        CommitField(title: o.kind == .niche ? "Alsó él magassága" : "Parapet", value: Input.string(o.sill), unit: "m") { s in
            guard let v = Input.offset(s) else { return false }
            change(o.id) { $0.sill = v }
            return true
        }
        CommitField(title: "Távolság a fal elejétől", value: Input.string(distance(o)), unit: "m", error: fits) { s in
            guard let d = Input.offset(s), d + o.width <= length + 0.002 else { return false }
            change(o.id) { $0.position = min(1, (d + $0.width / 2) / length) }
            return true
        }
        if o.kind == .niche {
            CommitField(title: "Mélység", value: Input.string(o.depth ?? 0.15), unit: "m") { s in
                guard let v = Input.length(s) else { return false }
                change(o.id) { $0.depth = v }
                return true
            }
        }
        Button("Törlés", role: .destructive) { edit("Nyílás törlése") { $0.openings.removeAll { $0.id == o.id } } }
    }

    private func explanation(_ q: WallQuality) -> String {
        switch q.grade {
        case .good: "Sok, jól illeszkedő pont: a fal helye megbízható."
        case .medium: "Használható, de egy kézi mérés tovább javíthatja."
        case .weak: "Bizonytalan fal: mérd meg lézerrel vagy mérőszalaggal."
        }
    }
}
