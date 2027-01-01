import FloorPlanKit
import SwiftUI

struct WallEditorView: View {
    let projectID: UUID, roomID: UUID, wallID: UUID
    @Environment(ProjectStore.self) private var store
    @State private var editing: Opening?

    var body: some View {
        if let room = store.room(project: projectID, room: roomID), let i = room.wallIndex(wallID) {
            form(room, i)
        } else {
            ContentUnavailableView("A fal nem található", systemImage: "questionmark.square.dashed")
        }
    }

    private func form(_ room: Room, _ i: Int) -> some View {
        var copy = room
        let checks = Adjustment.apply(to: &copy)
        var options = PlanRenderer.Options()
        options.selectedWall = wallID
        let measurements = room.measurements(forWall: wallID)
        let openings = room.openings.filter { $0.wallID == wallID }
        let length = room.wallLength(i)
        return Form {
            Section {
                PlanCanvas(rooms: [room], thickness: store.settings.defaultThickness, options: options, cornerNumbers: true)
                    .frame(height: 240).listRowInsets(EdgeInsets())
                LabeledContent("Jelenlegi hossz", value: Format.precise(length))
                LabeledContent("Szkennelt hossz", value: Format.precise(room.scannedWallLength(i)))
            }
            Section("LiDAR-minőség") { quality(room.walls[i]) }
            Section {
                ForEach(measurements) { m in
                    let c = checks.first { $0.id == m.id }
                    VStack(alignment: .leading, spacing: 2) {
                        LabeledContent(m.source.title, value: Format.precise(m.value))
                        if let c {
                            Text("Eltérés a szkenneléstől: \(millimeters(c.deviation)) · maradék hiba: \(millimeters(c.residual))")
                                .font(.caption).foregroundStyle(.secondary)
                            CheckText(check: c)
                        }
                    }
                    .swipeActions {
                        Button("Törlés", role: .destructive) { edit { $0.measurements.removeAll { $0.id == m.id } } }
                    }
                }
                if measurements.isEmpty { Text("Ehhez a falhoz még nincs mérés.").foregroundStyle(.secondary) }
            } header: { Text("Mérések") } footer: {
                Text("Egy falhoz több mérést is megadhatsz: az app a pontosságuk szerint súlyozva átlagolja őket (a lézeres mérés számít a legtöbbet).")
            }
            MeasurementInput { value, source in
                edit { $0.measurements.append(Measurement(target: .wall(wallID), value: value, source: source)) }
            }
            Section("Nyílások és falfülkék") {
                ForEach(openings) { o in
                    Button { editing = o } label: {
                        LabeledContent(o.kind.title, value: "\(Format.meters(o.width)) × \(Format.meters(o.height))"
                                       + (o.kind == .niche ? o.depth.map { ", mély \(Format.meters($0))" } ?? "" : ""))
                    }
                    .foregroundStyle(.primary)
                    .swipeActions {
                        Button("Törlés", role: .destructive) { edit { $0.openings.removeAll { $0.id == o.id } } }
                    }
                }
                Button("Nyílás vagy fülke hozzáadása", systemImage: "plus") {
                    editing = Opening(kind: .door, wallID: wallID, position: 0.5, width: min(0.9, length), height: 2.1)
                }
            }
        }
        .navigationTitle("\(i + 1). fal – \(room.name)")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .sheet(item: $editing) { o in
            OpeningEditor(opening: o, wallLength: length) { new in
                edit { r in
                    if let k = r.openings.firstIndex(where: { $0.id == new.id }) { r.openings[k] = new } else { r.openings.append(new) }
                }
            }
        }
    }

    @ViewBuilder private func quality(_ wall: Wall) -> some View {
        LabeledContent("Besorolás") { QualityBadge(wall: wall) }
        if let q = wall.quality {
            LabeledContent("Mélységpontok", value: "\(q.points)")
            LabeledContent("Szórás", value: "\(Format.number(q.rms * 1000, 1)) mm")
            LabeledContent("Lefedettség", value: "\(Format.number(q.coverage * 100, 0))%")
            Text(explanation(q)).font(.footnote).foregroundStyle(.secondary)
        } else {
            Text(wall.isVirtual ? "Ezt a falat a szkenner nem látta, csak a szoba lezárásához került be. Mérd meg kézzel."
                 : "Ehhez a falhoz nincs elég LiDAR-adat. A pontossághoz érdemes kézzel megmérni.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func explanation(_ q: WallQuality) -> String {
        let base = switch q.grade {
        case .good: "Sok, jól illeszkedő pont: a fal helye megbízható."
        case .medium: "Használható, de egy kézi mérés tovább javíthatja."
        case .weak: "Bizonytalan fal: mérd meg lézerrel vagy mérőszalaggal."
        }
        return base + " A szórás azt mutatja, mennyire szóródnak a pontok a fal síkja körül; a lefedettség azt, hogy a fal hosszának mekkora részéről van adat."
    }

    private func millimeters(_ v: Double) -> String { (v > 0 ? "+" : "") + Format.number(v * 1000, 1) + " mm" }
    private func edit(_ change: (inout Room) -> Void) { store.updateRoom(project: projectID, room: roomID, change) }
}

private struct OpeningEditor: View {
    let opening: Opening
    let wallLength: Double
    let onSave: (Opening) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var kind: Opening.Kind
    @State private var width: String
    @State private var height: String
    @State private var sill: String
    @State private var distance: String
    @State private var depth: String

    init(opening o: Opening, wallLength: Double, onSave: @escaping (Opening) -> Void) {
        opening = o; self.wallLength = wallLength; self.onSave = onSave
        _kind = State(initialValue: o.kind)
        _width = State(initialValue: Input.string(o.width))
        _height = State(initialValue: Input.string(o.height))
        _sill = State(initialValue: Input.string(o.sill))
        _distance = State(initialValue: Input.string(max(0, o.position * wallLength - o.width / 2)))
        _depth = State(initialValue: Input.string(o.depth ?? 0.15))
    }

    private var result: Opening? {
        guard let w = Input.length(width), let h = Input.length(height), let s = Input.offset(sill),
              let d = Input.offset(distance), d + w <= wallLength + 0.002 else { return nil }
        let niche = kind == .niche ? Input.length(depth) : nil
        if kind == .niche && niche == nil { return nil }
        var o = opening
        o.depth = niche
        o.kind = kind; o.width = w; o.height = h; o.sill = s
        o.position = min(1, (d + w / 2) / wallLength)
        return o
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Típus", selection: $kind) {
                        ForEach(Opening.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    DecimalField(title: "Szélesség", text: $width)
                    DecimalField(title: "Magasság", text: $height)
                    DecimalField(title: kind == .niche ? "Alsó él magassága" : "Parapetmagasság", text: $sill)
                    DecimalField(title: "Távolság a fal elejétől", text: $distance)
                    if kind == .niche { DecimalField(title: "Mélység", text: $depth) }
                } footer: {
                    Text("A fal hossza \(Format.precise(wallLength)). A fal eleje a kisebb sorszámú sarok (az utolsó falnál az utolsó sarok).")
                    if result == nil { Text("Ellenőrizd az értékeket: \(kind == .niche ? "a fülkének" : "a nyílásnak") el kell férnie a falon.").foregroundStyle(.red) }
                }
            }
            .navigationTitle(kind == .niche ? "Falfülke" : kind == .opening ? "Átjáró" : "Nyílászáró")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Mégse") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Mentés") { if let result { onSave(result); dismiss() } }.disabled(result == nil)
                }
            }
        }
    }
}
