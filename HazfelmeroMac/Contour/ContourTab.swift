import FloorPlanKit
import SwiftUI

/// Egy szoba kontúrjának, nyílásainak és bútorainak szerkesztője.
struct ContourTab: View {
    let projectID: UUID, roomID: UUID
    @Environment(Workspace.self) private var workspace

    var body: some View {
        if workspace.store.room(project: projectID, room: roomID) != nil {
            ContourEditorPane(workspace: workspace, projectID: projectID, roomID: roomID)
                .id(roomID)
        } else {
            ContentUnavailableView("A szoba nem található", systemImage: "questionmark.square.dashed")
        }
    }
}

struct ContourEditorPane: View {
    @State private var model: ContourModel
    @State private var showPanel = true
    @Environment(ProjectStore.self) private var store

    init(workspace: Workspace, projectID: UUID, roomID: UUID) {
        _model = State(initialValue: ContourModel(workspace: workspace, projectID: projectID, roomID: roomID))
    }
    init(model: ContourModel) { _model = State(initialValue: model) }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                canvas
                Divider()
                statusBar
            }
            if showPanel {
                Divider()
                ContourPanel(model: model).frame(width: 300)
            }
        }
        .toolbar { toolbar }
        .task(id: model.stored?.pointsFile) { await model.load() }
        .onChange(of: model.stored) { model.roomChanged() }
    }

    private var canvas: some View {
        GeometryReader { geo in
            if let room = model.room {
                let drawing = ContourDrawing(model: model, room: room, theme: store.theme)
                ZStack(alignment: .topLeading) {
                    Canvas { context, size in drawing.draw(context, size: size) }
                        .accessibilityLabel("A szoba kontúrja: \(room.corners.count) sarok, \(Format.area(room.area))")
                        .accessibilityChildren { accessibility(room) }
                    ContourEvents(model: model)
                    readout(room, size: geo.size)
                    if let message = model.message {
                        Text(message).font(.callout).padding(10)
                            .background(.yellow, in: .rect(cornerRadius: 8)).foregroundStyle(.black)
                            .padding().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                            .allowsHitTesting(false)
                    }
                }
                .onChange(of: geo.size, initial: true) { _, size in model.size = size }
            }
        }
        .clipped()
    }

    @ViewBuilder private func accessibility(_ room: Room) -> some View {
        ForEach(room.corners.indices, id: \.self) { i in
            Button("\(i + 1). sarok") { model.selection = .corner(room.walls[i].id) }
            Button("\(i + 1). fal, \(Format.precise(room.wallLength(i)))") { model.selection = .wall(room.walls[i].id, at: room.wallLength(i) / 2) }
        }
        ForEach(room.openings) { o in Button("\(o.kind.title), \(Format.meters(o.width)) széles") { model.selection = .opening(o.id) } }
        ForEach(room.furniture) { f in Button(f.name) { model.selection = .furniture(f.id) } }
        ForEach(room.suggestions ?? []) { s in Button("Javaslat: \(s.title)") { model.selection = .suggestion(s.id) } }
    }

    /// Húzás közben a kurzor mellett: mi mennyiről mennyire változik.
    @ViewBuilder private func readout(_ room: Room, size: CGSize) -> some View {
        if let hit = model.dragHit, let start = model.dragStart, let at = model.cursor {
            let lines = readoutLines(hit, start, room)
            if !lines.isEmpty || model.problem != nil {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(lines, id: \.self) { Text($0) }
                    if let problem = model.problem { Text(problem).foregroundStyle(.red) }
                }
                .font(.callout.monospacedDigit())
                .fixedSize()
                .padding(8).background(.regularMaterial, in: .rect(cornerRadius: 8))
                // A kurzor mellett, a nézet széleinél a másik oldalra.
                .alignmentGuide(.leading) { d in -(at.x + 20 + d.width > size.width ? at.x - 20 - d.width : at.x + 20) }
                .alignmentGuide(.top) { d in -(at.y + 20 + d.height > size.height ? at.y - 20 - d.height : at.y + 20) }
                .allowsHitTesting(false)
            }
        }
    }

    private func readoutLines(_ hit: ContourModel.Hit, _ start: Room, _ room: Room) -> [String] {
        let snapped = model.snap.isEmpty ? [] : ["Illesztve: \(snapName(model.snap))"]
        switch hit {
        case .corner, .wall:
            let n = start.walls.count
            let ids: [UUID] = switch hit {
            case .corner(let k): [start.walls[(k + n - 1) % n].id, start.walls[k].id]
            case .wall(let i, _): [start.walls[(i + n - 1) % n].id, start.walls[i].id, start.walls[(i + 1) % n].id]
            default: []
            }
            let changes = WallChange.all(start, room)
            var lines = ids.compactMap { id in changes.first { $0.id == id } }.compactMap { c -> String? in
                guard let old = c.old, let new = c.new else { return nil }
                // Az eltolt fal saját hossza csak akkor érdekes, ha változik.
                if case .wall = hit, c.id == ids[1], !c.changed { return nil }
                return "\(c.number). fal: \(Format.meters(old)) → \(Format.meters(new)) (\(WallChange.difference(new - old, fine: false)))"
            }
            if case .wall(let i, _) = hit, room.corners.count == start.corners.count {
                let d = dot(room.corners[i] - start.corners[i], start.outwardNormal(i))
                lines.insert("Eltolás: \(WallChange.difference(d, fine: false))", at: 0)
            }
            return lines + [WallChange.areaText(start.area, room.area)] + snapped
        case .opening(let id), .openingEnd(let id, _):
            guard let s = room.openingSpan(id) else { return [] }
            return ["Szélesség: \(Format.precise(s.end - s.start))", "A fal elejétől: \(Format.precise(s.start))",
                    "A fal végétől: \(Format.precise(room.wallLength(s.wall) - s.end))"] + snapped
        case .furniture(let id), .resize(let id, _, _), .rotate(let id):
            guard let f = room.furniture.first(where: { $0.id == id }) else { return [] }
            let p = model.coordinates(f.center)
            return switch hit {
            case .rotate: ["Szög: \(Format.number((f.angle + model.turn.angle) * 180 / .pi, 0))°"]
            case .resize: ["\(Format.meters(f.size.x)) × \(Format.meters(f.size.y))"]
            default: ["X \(Format.meters(p.x)) · Y \(Format.meters(p.y))"]
            }
        case .suggestion, .empty: return []
        }
    }

    private func snapName(_ key: String) -> String {
        if key == "r" { return "derékszög" }
        if key.contains("L") { return key.contains("a") || key.contains("b") ? "tengely és LiDAR" : "LiDAR" }
        return key == "LiDAR" || key == "közép" ? key : "tengely"
    }

    private var statusBar: some View {
        HStack(spacing: 14) {
            if let cursor = model.cursor {
                let p = model.coordinates(model.projection.plan(cursor))
                Text("X \(Format.number(p.x, 3)) m   Y \(Format.number(p.y, 3)) m").monospacedDigit()
            }
            if model.loading { ProgressView().controlSize(.small); Text("LiDAR-pontok betöltése…") }
            else if model.underlay != nil {
                if model.showLow { legend(ContourUnderlay.low, "LiDAR 0,3–1,2 m") }
                if model.showHigh { legend(ContourUnderlay.high, "1,2–2,0 m") }
            } else if model.stored?.pointsFile == nil {
                Text("Ehhez a szobához nincs mentett LiDAR-pont.")
            }
            Spacer()
            Text("⌘+görgő: nagyítás · szóköz+húzás: mozgatás · ⌥: illesztés nélkül").lineLimit(1)
        }
        .font(.caption).foregroundStyle(.secondary)
        .padding(.horizontal, 10).frame(height: 24)
        .background(.bar)
    }

    private func legend(_ color: SIMD3<Double>, _ text: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(Color(red: color.x, green: color.y, blue: color.z)).frame(width: 8, height: 8)
            Text(text)
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Button("Teljes nézet", systemImage: "arrow.up.left.and.arrow.down.right") { model.fit() }
                .keyboardShortcut("0", modifiers: .command)
                .help("Teljes nézet (⌘0)")
            Menu("Bútor hozzáadása", systemImage: "sofa") {
                ForEach(model.furnitureMenu, id: \.self) { name in Button(name) { model.addFurniture(name) } }
            }
            .help("Bútor hozzáadása a szoba közepére")
            Menu("Rétegek", systemImage: "square.3.layers.3d") {
                Toggle("LiDAR 0,3–1,2 m", isOn: $model.showLow).disabled(model.points == nil)
                Toggle("LiDAR 1,2–2,0 m", isOn: $model.showHigh).disabled(model.points == nil)
                Toggle("Bútorok", isOn: $model.showFurniture)
            }
            .help("Megjelenített rétegek")
            Button("Szerkesztőpanel", systemImage: "slider.horizontal.3") { showPanel.toggle() }
                .help("Tulajdonságok, javaslatok és változások")
        }
    }
}
