import FloorPlanKit
import SwiftUI

/// Oldalpanel: a kijelölt elem pontos értékei, a javaslatok és a változások.
struct ContourPanel: View {
    let model: ContourModel
    @State private var movingStart = false
    @State private var sheet: ContourDetailSheet.Kind?
    @State private var confirmRestore = false

    var body: some View {
        ScrollView {
            if let room = model.stored {
                VStack(alignment: .leading, spacing: 14) {
                    selection(room).id(model.selection)
                    Divider()
                    suggestions(room)
                    Divider()
                    changes(room)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .sheet(item: $sheet) { kind in
            if let i = model.wallIndex, let room = model.stored {
                ContourDetailSheet(kind: kind, wallLength: room.wallLength(i)) { value in
                    switch value {
                    case .jog(let start, let width, let depth):
                        if model.apply(depth > 0 ? "Beugrás hozzáadása" : "Pillér hozzáadása", { $0.addJog(onWall: i, start: start, width: width, depth: depth) }) {
                            model.selection = nil
                        }
                    case .niche(let start, let sill, let width, let height, let depth):
                        model.apply("Falfülke hozzáadása", failure: "A falfülke nem fér el ezen a falon.") {
                            $0.addNiche(onWall: i, start: start, sill: sill, width: width, height: height, depth: depth)
                        }
                    }
                }
            }
        }
        .confirmationDialog("Visszaállítod az eredeti alakot?", isPresented: $confirmRestore) {
            Button("Eredeti visszaállítása", role: .destructive) { model.restoreOriginal() }
            Button("Mégse", role: .cancel) {}
        } message: {
            Text("A kontúr módosításai, az elfogadott részletek és az azóta felvett nyílások elvesznek. ⌘Z-vel visszavonható.")
        }
    }

    // MARK: Kijelölés

    @ViewBuilder private func selection(_ room: Room) -> some View {
        if let k = model.cornerIndex, room.corners.indices.contains(k) { corner(room, k) }
        else if let i = model.wallIndex { wall(room, i) }
        else if let o = model.opening { opening(room, o) }
        else if let f = model.furniture { furniture(f) }
        else if let s = model.suggestion {
            Text(s.title).font(.headline)
            Text(s.subtitle).font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Elfogadás") { model.accept([s]) }.buttonStyle(.borderedProminent)
                Button("Elvetés") { model.reject(s) }
            }
        } else {
            Text(room.name).font(.headline)
            Text("\(Format.area(room.area)) · kerület \(Format.meters(room.perimeter))").foregroundStyle(.secondary)
            Text("Kattints egy sarokra, falra, nyílásra vagy bútorra. Nyilak: 1 cm, ⌥ 1 mm, ⇧ 10 cm. Dupla kattintás a falon: új sarok. A jobb gomb helyi menüt ad.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func corner(_ room: Room, _ k: Int) -> some View {
        let p = model.coordinates(room.corners[k])
        Text("\(k + 1). sarok").font(.headline)
        ContourField(title: "X", value: p.x, digits: 3) { model.moveCorner(k, to: model.position(Vec2($0, p.y))) }
        ContourField(title: "Y", value: p.y, digits: 3) { model.moveCorner(k, to: model.position(Vec2(p.x, $0))) }
        Button("Sarok törlése", systemImage: "trash", role: .destructive) { model.removeCorner(k) }
    }

    @ViewBuilder private func wall(_ room: Room, _ i: Int) -> some View {
        let L = room.wallLength(i), n = room.walls.count
        HStack {
            Text("\(i + 1). fal").font(.headline)
            QualityBadge(wall: room.walls[i])
        }
        ContourField(title: "Hossz", value: L, digits: 3) { model.setWallLength(i, $0, movingStart: movingStart) }
        Picker("Mozduló vég", selection: $movingStart) {
            Text("\(i + 1). sarok").tag(true)
            Text("\((i + 1) % n + 1). sarok").tag(false)
        }
        .pickerStyle(.segmented)
        ContourField(title: "Eltolás (+ kifelé)", value: 0, digits: 1, unit: "cm") { model.moveWall(i, by: $0 / 100) }
        Menu("Nyílás hozzáadása") {
            ForEach(Opening.Kind.allCases, id: \.self) { kind in
                Button(kind.title) {
                    if case .wall(_, let t) = model.selection { model.addOpening(kind, wall: i, at: t) }
                }
            }
        }
        HStack {
            Button("Beugrás / pillér…") { sheet = .jog }
            Button("Falfülke…") { sheet = .niche }
        }
        Button("Sarok beszúrása") { if case .wall(_, let t) = model.selection { model.insertCorner(wall: i, at: t) } }
    }

    @ViewBuilder private func opening(_ room: Room, _ o: Opening) -> some View {
        if let s = room.openingSpan(o.id) {
            Text("\(o.kind.title) · \(s.wall + 1). fal").font(.headline)
            Picker("Típus", selection: Binding(get: { o.kind }, set: { kind in
                model.editOpening("Nyílás típusa", o.id) { $0.kind = kind; $0.depth = kind == .niche ? $0.depth ?? 0.15 : nil }
            })) {
                ForEach(Opening.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            ContourField(title: "Szélesség", value: o.width, digits: 3) { v in
                // A fal elejéhez közelebbi szél marad.
                guard v >= Room.minOpeningWidth else { model.show("A szélesség legalább 10 cm."); return }
                model.editOpening("Nyílás átméretezése", o.id) { $0.width = v; $0.position = (max(0, s.start) + v / 2) / room.wallLength(s.wall) }
            }
            ContourField(title: "A fal elejétől", value: s.start, digits: 3) { v in
                model.editOpening("Nyílás mozgatása", o.id) { $0.position = (v + o.width / 2) / room.wallLength(s.wall) }
            }
            ContourField(title: "Magasság", value: o.height, digits: 3) { v in
                if v > 0 { model.editOpening("Nyílás magassága", o.id) { $0.height = v } }
            }
            ContourField(title: o.kind == .niche ? "Alja a padlótól" : "Parapet", value: o.sill, digits: 3) { v in
                if v >= 0 { model.editOpening("Parapetmagasság", o.id) { $0.sill = v } }
            }
            if o.kind == .niche {
                ContourField(title: "Mélység", value: o.depth ?? 0.15, digits: 3) { v in
                    if v > 0 { model.editOpening("Falfülke mélysége", o.id) { $0.depth = v } }
                }
            }
            Button("Törlés", systemImage: "trash", role: .destructive) { model.delete() }
        }
    }

    @ViewBuilder private func furniture(_ f: Furniture) -> some View {
        let p = model.coordinates(f.center), degrees = (f.angle + model.turn.angle) * 180 / .pi
        Text(f.name).font(.headline)
        ContourTextField(title: "Név", value: f.name) { name in model.editFurniture("Bútor átnevezése", f.id) { $0.name = name } }
        Menu("Típus") {
            ForEach(model.furnitureMenu, id: \.self) { name in Button(name) { model.editFurniture("Bútor típusa", f.id) { $0.name = name } } }
        }
        ContourField(title: "Szélesség", value: f.size.x, digits: 3) { v in
            if v >= 0.05 { model.editFurniture("Bútor átméretezése", f.id) { $0.size.x = v } }
        }
        ContourField(title: "Mélység", value: f.size.y, digits: 3) { v in
            if v >= 0.05 { model.editFurniture("Bútor átméretezése", f.id) { $0.size.y = v } }
        }
        ContourField(title: "Magasság", value: f.height, digits: 3) { v in
            if v > 0 { model.editFurniture("Bútor átméretezése", f.id) { $0.height = v } }
        }
        ContourField(title: "Szög", value: degrees, digits: 1, unit: "°") { v in
            model.editFurniture("Bútor forgatása", f.id) { $0.angle = v * .pi / 180 - model.turn.angle }
        }
        ContourField(title: "X", value: p.x, digits: 3) { v in
            model.editFurniture("Bútor mozgatása", f.id) { $0.center = model.position(Vec2(v, p.y)) }
        }
        ContourField(title: "Y", value: p.y, digits: 3) { v in
            model.editFurniture("Bútor mozgatása", f.id) { $0.center = model.position(Vec2(p.x, v)) }
        }
        HStack {
            Button("Forgatás 90°") { model.editFurniture("Bútor forgatása", f.id) { $0.angle += .pi / 2 } }
            Button("Törlés", systemImage: "trash", role: .destructive) { model.delete() }
        }
    }

    // MARK: Javaslatok és változások

    @ViewBuilder private func suggestions(_ room: Room) -> some View {
        let list = room.suggestions ?? [], certain = list.filter(\.isCertain)
        Text("Javaslatok").font(.headline)
        ForEach(Array(list.enumerated()), id: \.element.id) { k, s in
            HStack(alignment: .top) {
                Button { model.selection = .suggestion(s.id) } label: { SuggestionText(number: k + 1, suggestion: s) }
                    .buttonStyle(.plain)
                Spacer()
                Button("Elfogadás", systemImage: "checkmark") { model.accept([s]) }.labelStyle(.iconOnly).help("Elfogadás")
                Button("Elvetés", systemImage: "xmark") { model.reject(s) }.labelStyle(.iconOnly).help("Elvetés")
            }
            .padding(4)
            .background(model.suggestion?.id == s.id ? Color.orange.opacity(0.18) : .clear, in: .rect(cornerRadius: 6))
        }
        if list.isEmpty { Text("Nincs elbírálandó javaslat.").font(.callout).foregroundStyle(.secondary) }
        if !certain.isEmpty { Button("Összes biztos elfogadása (\(certain.count))") { model.accept(certain) } }
        HStack {
            Button("Újrakeresés", systemImage: "sparkle.magnifyingglass") { model.search() }
                .disabled(model.points == nil || model.searching)
                .help("Beugrások, pillérek és fülkék keresése a mentett LiDAR-pontokban")
            if model.searching { ProgressView().controlSize(.small) }
        }
    }

    @ViewBuilder private func changes(_ room: Room) -> some View {
        Text("Változások az eredetihez képest").font(.headline)
        if let base = model.base, let now = model.room {
            let list = WallChange.between(base, now)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(list) { WallChangeRow(change: $0, fine: true) }
                if list.isEmpty { Text("A falak hossza nem változott.").foregroundStyle(.secondary) }
                AreaChangeRow(old: base.area, new: now.area)
                if base.openings.count != now.openings.count {
                    Text("Nyílások és falfülkék: \(base.openings.count) → \(now.openings.count)")
                }
            }
            .font(.callout.monospacedDigit())
        }
        Button("Eredeti visszaállítása…", systemImage: "arrow.counterclockwise") { confirmRestore = true }
            .disabled(room.original == nil)
    }
}

/// Számmező: Returnre érvényesít, külső változásra frissül.
struct ContourField: View {
    let title: String
    let value: Double
    var digits = 3
    var unit = "m"
    let commit: (Double) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    private var shown: String { Format.number(abs(value) < 0.00005 ? 0 : value, digits) }

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                TextField("", text: $text)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 90)
                    .focused($focused)
                    .onSubmit(submit)
                    .accessibilityLabel(title)
                Text(unit).foregroundStyle(.secondary).frame(width: 20, alignment: .leading)
            }
        }
        .onChange(of: shown, initial: true) { text = shown }
        .onChange(of: focused) { if !focused { text = shown } }
        .help("Írd be az értéket, majd nyomj Returnt")
    }

    private func submit() {
        let s = text.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-").filter { !$0.isWhitespace }
        if text != shown, let v = Double(s), v.isFinite, abs(v) <= 1000 { commit(v) }
        text = shown
    }
}

private struct ContourTextField: View {
    let title: String
    let value: String
    let commit: (String) -> Void
    @State private var text = ""

    var body: some View {
        TextField(title, text: $text)
            .onSubmit {
                let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty, t != value { commit(t) } else { text = value }
            }
            .onChange(of: value, initial: true) { text = value }
    }
}

/// Beugrás/pillér vagy falfülke méretei centiméterben.
struct ContourDetailSheet: View {
    enum Kind: String, Identifiable { case jog, niche; var id: String { rawValue } }
    enum Value {
        case jog(start: Double, width: Double, depth: Double)
        case niche(start: Double, sill: Double, width: Double, height: Double, depth: Double)
    }
    let kind: Kind
    let wallLength: Double
    let onAdd: (Value) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var outward = true
    @State private var start: String
    @State private var width: String
    @State private var depth = "15"
    @State private var sill = "90"
    @State private var height = "40"

    init(kind: Kind, wallLength: Double, onAdd: @escaping (Value) -> Void) {
        self.kind = kind; self.wallLength = wallLength; self.onAdd = onAdd
        let w = min(40, (wallLength * 50).rounded())
        _width = State(initialValue: Format.number(w, 0))
        _start = State(initialValue: Format.number(max(0, ((wallLength * 100 - w) / 2).rounded(.down)), 0))
    }

    private var value: Value? {
        func number(_ s: String) -> Double? {
            Double(s.replacingOccurrences(of: ",", with: ".").filter { !$0.isWhitespace }).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        }
        guard let s = number(start), let w = number(width), let d = number(depth),
              w >= 1, d >= 1, d <= 500, s + w <= wallLength * 100 + 0.2 else { return nil }
        if kind == .jog { return .jog(start: s / 100, width: w / 100, depth: (outward ? d : -d) / 100) }
        guard let p = number(sill), let h = number(height), h >= 1, p + h <= 1000 else { return nil }
        return .niche(start: s / 100, sill: p / 100, width: w / 100, height: h / 100, depth: d / 100)
    }

    var body: some View {
        Form {
            Text(kind == .jog ? "Beugrás / pillér" : "Falfülke").font(.headline)
            if kind == .jog {
                Picker("Irány", selection: $outward) {
                    Text("Beugrás a falba").tag(true)
                    Text("Pillér a szobába").tag(false)
                }
                .pickerStyle(.segmented)
            }
            TextField("Távolság a fal elejétől (cm)", text: $start)
            if kind == .niche { TextField("Alja a padlótól (cm)", text: $sill) }
            TextField("Szélesség (cm)", text: $width)
            if kind == .niche { TextField("Magasság (cm)", text: $height) }
            TextField("Mélység (cm)", text: $depth)
            Text("A fal hossza \(Format.number(wallLength * 100, 1)) cm.").font(.caption).foregroundStyle(.secondary)
            if value == nil { Text("Ellenőrizd az értékeket: a részletnek el kell férnie a falon.").font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Mégse", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Hozzáadás") { if let value { onAdd(value); dismiss() } }
                    .keyboardShortcut(.defaultAction).disabled(value == nil)
            }
        }
        .padding()
        .frame(width: 380)
    }
}
