import FloorPlanKit
import SwiftUI

/// Egy szoba kontúrjának kézi szerkesztése a mentett LiDAR-pontok fölött. Másolaton dolgozik, csak a „Kész” ment.
struct ContourEditorView: View {
    let projectID: UUID, roomID: UUID
    @Environment(ProjectStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let room = store.room(project: projectID, room: roomID) {
            ContourEditor(projectID: projectID, room: room)
        } else {
            ContentUnavailableView {
                Label("A szoba nem található", systemImage: "questionmark.square.dashed")
            } actions: { Button("Bezárás") { dismiss() } }
        }
    }
}

private enum Selection: Equatable { case corner(Int), wall(Int, at: Double), suggestion(UUID) }

private struct ContourEditor: View {
    let projectID: UUID
    let initial: Room
    @Environment(ProjectStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var room: Room
    @State private var undo: [Room] = []
    @State private var redo: [Room] = []
    @State private var selection: Selection?
    @State private var points: ScanPoints?
    @State private var underlay: ContourUnderlay?
    @State private var loading = true
    @State private var searching = false

    @State private var fitBounds: Bounds2
    @State private var zoom = 1.0
    @State private var pan = CGSize.zero
    @State private var drag: Drag?
    /// Az egyujjas húzás helye; a kiírás az ellenkező oldalra kerül.
    @State private var finger = CGPoint.zero
    @State private var lastTap: (time: Date, at: CGPoint)?
    @State private var showChanges: ChangesSheet.Mode?
    @State private var snap = ""

    @State private var step = 0.01
    @State private var message: String?
    @State private var messageRound = 0
    @State private var showShift = false
    @State private var shiftText = ""
    @State private var sheet: DetailSheet.Kind?
    @State private var confirmRestore = false
    @State private var confirmCancel = false

    private enum Drag {
        case pan(start: CGSize)
        case corner(Int, start: Room, active: Bool)
        case wall(Int, start: Room, active: Bool)
        /// Kétujjas mozdulat közben (és után) a még lent lévő ujj nem mozgat semmit.
        case ignored
    }

    private let turn: Rigid2

    init(projectID: UUID, room: Room) {
        self.projectID = projectID; initial = room
        let turn = Rigid2(angle: -dominantAngle(room.scannedCorners))
        self.turn = turn
        _room = State(initialValue: room)
        _fitBounds = State(initialValue: Bounds2(room.corners.map(turn.apply)))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                canvas
                Divider()
                ScrollView { panel.padding() }
                    .frame(height: 210)
                    .scrollBounceBehavior(.basedOnSize)
                    .background(.bar)
            }
            .navigationTitle(room.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
        }
        .task { await load() }
        .sensoryFeedback(.impact(weight: .light), trigger: snap) { _, new in !new.isEmpty }
        .sheet(item: $sheet) { kind in
            if case .wall(let i, _) = selection, room.walls.indices.contains(i) {
                DetailSheet(kind: kind, wallLength: room.wallLength(i)) { add($0, wall: i) }
                    .presentationDetents([.medium, .large])
            }
        }
        .alert("Fal eltolása (cm)", isPresented: $showShift) {
            TextField("cm", text: $shiftText).keyboardType(.decimalPad)
            Button("Kifelé") { shift(1) }
            Button("Befelé") { shift(-1) }
            Button("Mégse", role: .cancel) {}
        }
        .sheet(item: $showChanges) { mode in
            ChangesSheet(mode: mode, old: initial, new: room) {
                showChanges = nil
                save()
            }
            .presentationDetents([.medium, .large])
        }
        .confirmationDialog("Visszaállítod a szkennelt alakot?", isPresented: $confirmRestore, titleVisibility: .visible) {
            Button("Vissza a szkennelt alakra", role: .destructive) {
                apply("Nincs mit visszaállítani.") { r in r.restoreOriginal(); return true }
                selection = nil
            }
            Button("Mégse", role: .cancel) {}
        } message: { Text("A kontúr kézi módosításai és az elfogadott részletek elvesznek.") }
        .confirmationDialog("Elveted a módosításokat?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Elvetés", role: .destructive) { dismiss() }
            Button("Szerkesztés folytatása", role: .cancel) {}
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Mégse") { if room == initial { dismiss() } else { confirmCancel = true } }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button("Visszavonás", systemImage: "arrow.uturn.backward") {
                guard let last = undo.popLast() else { return }
                redo.append(room)
                let old = room
                room = last; selection = nil; announce(since: old)
            }
            .disabled(undo.isEmpty)
            Button("Újra", systemImage: "arrow.uturn.forward") {
                guard let next = redo.popLast() else { return }
                undo.append(room)
                let old = room
                room = next; selection = nil; announce(since: old)
            }
            .disabled(redo.isEmpty)
            Menu("Továbbiak", systemImage: "ellipsis") {
                Button("Részletek újrakeresése", systemImage: "sparkle.magnifyingglass") { search() }
                    .disabled(points == nil || searching)
                Button("Vissza a szkennelt alakra", systemImage: "arrow.counterclockwise", role: .destructive) { confirmRestore = true }
                    .disabled(room.original == nil)
            }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button("Kész") {
                // Alakváltozásnál előbb megmutatjuk, mi változott.
                if WallChange.between(initial, room).isEmpty, initial.openings == room.openings { save() }
                else { showChanges = .confirm }
            }
        }
    }

    private func save() {
        if room != initial { store.updateRoom(project: projectID, room: room.id) { $0 = room } }
        dismiss()
    }

    // MARK: Rajz

    /// Nagyításkor vagy 1 mm-es léptetésnél milliméteres kijelzés.
    private var fine: Bool { step < 0.005 || zoom >= 4 }
    private func fit() {
        fitBounds = Bounds2(room.corners.map(turn.apply)); zoom = 1; pan = .zero
    }

    private func projection(_ size: CGSize) -> ContourProjection {
        ContourProjection(turn: turn, bounds: fitBounds, size: size, zoom: zoom, pan: pan)
    }

    private var canvas: some View {
        GeometryReader { geo in
            let pr = projection(geo.size)
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
                    draw(context, pr)
                }
                .contentShape(Rectangle())
                .gesture(dragGesture(geo.size))
                .gesture(TwoFingerGesture(kind: .pinch) { twoFingers($0, geo.size) })
                .gesture(TwoFingerGesture(kind: .pan) { twoFingers($0, geo.size) })
                .accessibilityLabel("A szoba kontúrja: \(room.corners.count) sarok, \(Format.area(room.area))")
                .accessibilityChildren {
                    ForEach(room.corners.indices, id: \.self) { i in
                        Button("\(i + 1). sarok") { selection = .corner(i) }
                        Button("\(i + 1). fal, \(Format.precise(room.wallLength(i)))") { selection = .wall(i, at: room.wallLength(i) / 2) }
                    }
                    ForEach(room.suggestions ?? []) { s in Button("Javaslat: \(s.title)") { selection = .suggestion(s.id) } }
                }
                dragReadout(pr, size: geo.size)
                if let message {
                    Text(message).font(.footnote).multilineTextAlignment(.center)
                        .padding(10).background(.yellow, in: .rect(cornerRadius: 10)).foregroundStyle(.black)
                        .padding().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if dragged.walls.isEmpty, zoom != 1 || pan != .zero {
                    Button("Teljes nézet", systemImage: "arrow.up.left.and.arrow.down.right") { withAnimation { fit() } }
                        .buttonStyle(.borderedProminent).padding(8)
                }
            }
        }
        .clipped()
    }

    /// A húzás által érintett falak, saroknál a sarok sorszáma is.
    private var dragged: (walls: [Int], corner: Int?) {
        let n = room.corners.count
        switch drag {
        case .corner(let k, _, true) where k < n: return ([(k + n - 1) % n, k], k)
        case .wall(let i, _, true) where i < n: return ([(i + n - 1) % n, i, (i + 1) % n], nil)
        default: return ([], nil)
        }
    }

    /// Húzás közben az érintett falak és a terület változása, az ujjtól távoli szélen; saroknál nagyítóval.
    @ViewBuilder private func dragReadout(_ pr: ContourProjection, size: CGSize) -> some View {
        let (walls, corner) = dragged
        if !walls.isEmpty {
            let below = finger.y < size.height / 2
            let changes = WallChange.all(initial, room)
            VStack(spacing: 8) {
                if below, let corner { loupe(corner, pr) }
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(walls, id: \.self) { i in
                        if let c = changes.first(where: { $0.id == room.walls[i].id }) { WallChangeRow(change: c, fine: fine) }
                    }
                    AreaChangeRow(old: initial.area, new: room.area)
                }
                .font(.footnote.monospacedDigit())
                .padding(10).background(.regularMaterial, in: .rect(cornerRadius: 12))
                if !below, let corner { loupe(corner, pr) }
            }
            .padding(8)
            .frame(width: size.width, height: size.height, alignment: below ? .bottom : .top)
            .allowsHitTesting(false)
        }
    }

    /// Nagyító a húzott sarokhoz.
    private func loupe(_ k: Int, _ pr: ContourProjection) -> some View {
        let side = 120.0
        var zoomed = pr
        zoomed.center = turn.apply(room.corners[k]); zoomed.scale = pr.scale * 3
        zoomed.mid = CGPoint(x: side / 2, y: side / 2)
        return Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            draw(context, zoomed)
        }
        .frame(width: side, height: side)
        .clipShape(Circle())
        .overlay(Circle().stroke(.gray, lineWidth: 2))
        .accessibilityHidden(true)
    }

    private func draw(_ context: GraphicsContext, _ pr: ContourProjection) {
        underlay?.draw(in: context, pr)
        let c = room.corners.map(pr.point), n = c.count
        guard n >= 3 else { return }
        // A megnyitáskori alak halvány szaggatott vonallal.
        if room.corners != initial.corners {
            var ghost = Path()
            ghost.addLines(initial.corners.map(pr.point)); ghost.closeSubpath()
            context.stroke(ghost, with: .color(.gray), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }
        for i in 0..<n {
            var path = Path()
            path.move(to: c[i]); path.addLine(to: c[(i + 1) % n])
            var selected = false
            if case .wall(i, _) = selection { selected = true }
            context.stroke(path, with: .color(selected ? .blue : .black),
                           style: StrokeStyle(lineWidth: selected ? 5 : 2, lineCap: .round, dash: room.walls[i].isVirtual ? [6, 4] : []))
        }
        // Falfülkék: a fal mögé rajzolt téglalap.
        for o in room.openings {
            guard let i = room.wallIndex(o.wallID) else { continue }
            let a = room.corners[i], d = normalized(room.corners[(i + 1) % n] - a), l = room.wallLength(i)
            let p = a + d * (o.position * l - o.width / 2), q = p + d * o.width
            let out = room.outwardNormal(i) * (o.kind == .niche ? o.depth ?? 0.1 : 0.05)
            var path = Path()
            path.addLines([p, p + out, q + out, q].map(pr.point))
            context.stroke(path, with: .color(o.kind == .niche ? .purple : .gray), lineWidth: 1.5)
        }
        for s in room.suggestions ?? [] {
            let o = room.outline(of: s)
            guard o.count == 4 else { continue }
            var path = Path()
            path.addLines(o.map(pr.point))
            let on = selection == .suggestion(s.id)
            context.fill(path, with: .color(.orange.opacity(on ? 0.4 : 0.15)))
            context.stroke(path, with: .color(.orange), style: StrokeStyle(lineWidth: on ? 3 : 2, dash: [5, 4]))
        }
        for i in 0..<n {
            let a = c[i], b = c[(i + 1) % n], len = hypot(b.x - a.x, b.y - a.y)
            guard len > 36 else { continue }
            let normal = turn.rotate(room.outwardNormal(i))
            var angle = atan2(b.y - a.y, b.x - a.x)
            if angle > .pi / 2 + 0.01 { angle -= .pi } else if angle <= -.pi / 2 + 0.01 { angle += .pi }
            var text = context
            text.translateBy(x: (a.x + b.x) / 2 - normal.x * 13, y: (a.y + b.y) / 2 - normal.y * 13)
            text.rotate(by: .radians(angle))
            let label = text.resolve(Text(Format.number(room.wallLength(i), 2)).font(.system(size: 12, weight: .semibold)).foregroundStyle(.black))
            let s = label.measure(in: CGSize(width: 200, height: 40))
            text.fill(Path(CGRect(x: -s.width / 2 - 2, y: -s.height / 2, width: s.width + 4, height: s.height)), with: .color(.white.opacity(0.8)))
            text.draw(label, at: .zero)
        }
        for (i, p) in c.enumerated() {
            let on = selection == .corner(i), r = on ? 11.0 : 7.0
            let circle = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
            context.fill(circle, with: .color(on ? .blue.opacity(0.35) : .white))
            context.stroke(circle, with: .color(.blue), lineWidth: 2)
            if on {
                context.fill(Path(ellipseIn: CGRect(x: p.x - 2, y: p.y - 2, width: 4, height: 4)), with: .color(.blue))
            }
        }
    }

    // MARK: Érintés

    // 22 pont sugár = 44 pontos célterület.
    private func hitCorner(_ p: CGPoint, _ pr: ContourProjection) -> Int? { pr.corner(at: p, in: room, radius: 22) }
    private func hitWall(_ p: CGPoint, _ pr: ContourProjection) -> (i: Int, t: Double)? { pr.wall(at: p, in: room, radius: 22) }

    private func select(_ p: CGPoint, _ pr: ContourProjection) {
        if let k = hitCorner(p, pr) { selection = .corner(k) }
        else if let s = pr.suggestion(at: p, in: room, radius: 18) { selection = .suggestion(s.id) }
        else if let w = hitWall(p, pr) { selection = .wall(w.i, at: w.t) }
        else { selection = nil }
    }

    private func dragGesture(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                let pr = projection(size)
                finger = v.location
                // Megszakadt kétujjas mozdulat után az új húzás tiszta lappal indul.
                if case .ignored = drag, v.translation == .zero { drag = nil }
                if drag == nil {
                    if let k = hitCorner(v.startLocation, pr) {
                        drag = .corner(k, start: room, active: false)
                    } else if case .wall(let i, _) = selection, hitWall(v.startLocation, pr)?.i == i {
                        drag = .wall(i, start: room, active: false)
                    } else {
                        drag = .pan(start: pan)
                    }
                }
                let moved = hypot(v.translation.width, v.translation.height) > 6
                let delta = pr.unturn(Vec2(v.translation.width, v.translation.height) / pr.scale)
                switch drag {
                case .pan(let start):
                    if moved { pan = CGSize(width: start.width + v.translation.width, height: start.height + v.translation.height) }
                case .corner(let k, let start, let active) where active || moved:
                    drag = .corner(k, start: start, active: true)
                    selection = .corner(k)
                    var r = start
                    let target = snapped(k, start, start.corners[k] + delta, pr)
                    if r.moveCorner(k, to: target) { room = r }
                case .wall(let i, let start, let active) where active || moved:
                    drag = .wall(i, start: start, active: true)
                    var r = start
                    // Centiméterre (nagyítva milliméterre) kerekítve.
                    let unit = fine ? 1000.0 : 100
                    let d = (dot(delta, start.outwardNormal(i)) * unit).rounded() / unit
                    if d == 0 { room = start } else if r.moveWall(i, by: d) { room = r }
                default: break
                }
            }
            .onEnded { v in
                switch drag {
                case .corner(_, let start, true), .wall(_, let start, true): record(start)
                case nil, .ignored: break
                default:
                    if hypot(v.translation.width, v.translation.height) <= 6 { tap(v.startLocation, size) }
                }
                drag = nil; snap = ""
            }
    }

    /// Dupla koppintás: ráközelít a pontra, nagyítva pedig visszaáll a teljes nézetre.
    private func tap(_ p: CGPoint, _ size: CGSize) {
        let now = Date()
        if let last = lastTap, now.timeIntervalSince(last.time) < 0.35, hypot(last.at.x - p.x, last.at.y - p.y) < 30 {
            lastTap = nil
            withAnimation { if zoom > 1.5 { fit() } else { magnify(by: 5 / zoom, around: p, size) } }
        } else {
            lastTap = (now, p)
            select(p, projection(size))
        }
    }

    private func magnify(by factor: Double, around p: CGPoint, _ size: CGSize) {
        // Legalább kb. 16 pont/cm elérhető legyen nagy szobánál is.
        let fitScale = projection(size).scale / zoom
        let new = min(max(20, 1600 / fitScale), max(0.5, zoom * factor)), k = new / zoom
        let a = CGSize(width: p.x - size.width / 2, height: p.y - size.height / 2)
        zoom = new
        pan = CGSize(width: a.width - (a.width - pan.width) * k, height: a.height - (a.height - pan.height) * k)
    }

    private func twoFingers(_ g: UIGestureRecognizer, _ size: CGSize) {
        switch g.state {
        case .began, .changed:
            // A félbehagyott egyujjas húzás visszaáll.
            if case .corner(_, let start, _) = drag { room = start }
            if case .wall(_, let start, _) = drag { room = start }
            drag = .ignored
            if let pinch = g as? UIPinchGestureRecognizer {
                if pinch.numberOfTouches > 1 { magnify(by: pinch.scale, around: pinch.location(in: pinch.view), size) }
                pinch.scale = 1
            } else if let two = g as? UIPanGestureRecognizer {
                let t = two.translation(in: two.view)
                pan = CGSize(width: pan.width + t.x, height: pan.height + t.y)
                two.setTranslation(.zero, in: two.view)
            }
        default: break
        }
    }

    /// Igazítás a szomszéd sarkokhoz (tengelyirány) vagy derékszöghöz, 10 ponton belül.
    private func snapped(_ k: Int, _ r: Room, _ p: Vec2, _ pr: ContourProjection) -> Vec2 {
        let n = r.corners.count
        let s = ContourSnap.corner(turn.apply(p), previous: turn.apply(r.corners[(k + n - 1) % n]),
                                   next: turn.apply(r.corners[(k + 1) % n]), tolerance: 10 / pr.scale)
        if s.key != snap { snap = s.key }
        return pr.unturn(s.point)
    }

    // MARK: Műveletek

    private func record(_ old: Room) {
        guard old != room else { return }
        undo.append(old); redo = []
        if undo.count > 100 { undo.removeFirst() }
        announce(since: old)
    }

    /// VoiceOver: a most megváltozott falak és a terület, a megnyitáskori értékekhez képest.
    private func announce(since old: Room) {
        let edited = Set(WallChange.between(old, room).map(\.id))
        guard !edited.isEmpty else { return }
        let lines = WallChange.all(initial, room).filter { edited.contains($0.id) }.map { $0.text(fine: fine) }
        AccessibilityNotification.Announcement((lines + [WallChange.areaText(initial.area, room.area)]).joined(separator: ". ")).post()
    }

    @discardableResult private func apply(_ failure: String, _ change: (inout Room) -> Bool) -> Bool {
        var r = room
        guard change(&r) else { show(failure); return false }
        let old = room
        room = r
        record(old)
        return true
    }

    private func show(_ text: String) {
        message = text
        messageRound += 1
        let round = messageRound
        AccessibilityNotification.Announcement(text).post()
        Task {
            try? await Task.sleep(for: .seconds(4))
            if round == messageRound { message = nil }
        }
    }

    private static let invalid = "Nem lehet: az eredmény érvénytelen alak lenne (egymást metsző vagy túl rövid falak)."

    private func nudge(_ k: Int, _ x: Double, _ y: Double) {
        apply(Self.invalid) { r in
            r.moveCorner(k, to: r.corners[k] + Rigid2(angle: -turn.angle).rotate(Vec2(x, y) * step))
        }
    }

    private func moveWall(_ i: Int, by d: Double) { apply(Self.invalid) { $0.moveWall(i, by: d) } }

    private func shift(_ sign: Double) {
        guard case .wall(let i, _) = selection, let cm = DetailSheet.number(shiftText), cm > 0, cm <= 1000 else {
            show("Adj meg egy 0 és 1000 cm közötti értéket."); return
        }
        moveWall(i, by: sign * cm / 100)
    }

    private func add(_ d: DetailSheet.Value, wall i: Int) {
        switch d {
        case .jog(let start, let width, let depth):
            if apply(Self.invalid, { $0.addJog(onWall: i, start: start, width: width, depth: depth) }) { selection = nil }
        case .niche(let start, let sill, let width, let height, let depth):
            apply("A falfülke nem fér el ezen a falon.") {
                $0.addNiche(onWall: i, start: start, sill: sill, width: width, height: height, depth: depth)
            }
        }
    }

    private func accept(_ list: [DetailSuggestion]) {
        var r = room, failed = 0
        for s in list where !r.accept(s) { failed += 1 }
        let old = room
        room = r
        record(old)
        selection = nil
        if failed > 0 { show(Self.invalid) }
    }

    private func load() async {
        defer { loading = false }
        guard let file = initial.pointsFile else { return }
        let url = store.captureURL(project: projectID, file: file)
        let corners = initial.corners, turn = turn
        let loaded = await Task.detached(priority: .userInitiated) { () -> (ScanPoints, ContourUnderlay?)? in
            guard let data = try? Data(contentsOf: url), let p = ScanPoints(data: data) else { return nil }
            return (p, ContourUnderlay(p, around: corners, turn: turn))
        }.value
        if let loaded { points = loaded.0; underlay = loaded.1 }
        else { show("A mentett LiDAR-pontok nem olvashatók be.") }
    }

    private func search() {
        guard let points else { return }
        searching = true
        let current = room
        Task {
            let found = await Task.detached(priority: .userInitiated) { DetailDetector.detect(current, points: points) }.value
            searching = false
            // Közben történt szerkesztés után a régi alakra számolt eredmény nem érvényes.
            guard current == room else { return }
            apply("") { $0.suggestions = found.isEmpty ? nil : found; return true }
            show(found.isEmpty ? "Nem találtam újabb részletet." : "\(found.count) javaslat: koppints a narancs szaggatott alakzatra.")
        }
    }

    // MARK: Alsó panel

    @ViewBuilder private var panel: some View {
        VStack(spacing: 10) {
            switch selection {
            case .corner(let k) where room.corners.indices.contains(k): cornerPanel(k)
            case .wall(let i, let t) where room.walls.indices.contains(i): wallPanel(i, t)
            case .suggestion(let id):
                if let s = room.suggestions?.first(where: { $0.id == id }) { suggestionPanel(s) } else { overview }
            default: overview
            }
            if !WallChange.between(initial, room).isEmpty {
                Button("Változások", systemImage: "list.bullet.rectangle") { showChanges = .info }
            }
            let lost = initial.measurements.filter { m in !room.measurements.contains { $0.id == m.id } }.count
            if lost > 0 {
                Text("\(lost) kézi mérés törlődik a mentéskor, mert az érintett falakat átrajzoltad.")
                    .font(.footnote).foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder private var overview: some View {
        Text("Koppints egy sarokra, falra vagy narancs javaslatra. Két ujjal nagyíthatsz.")
            .font(.subheadline).multilineTextAlignment(.center)
        if loading {
            ProgressView("LiDAR-pontok betöltése…").font(.footnote)
        } else if underlay != nil {
            HStack(spacing: 16) {
                legend(ContourUnderlay.low, "LiDAR 0,3–1,2 m")
                legend(ContourUnderlay.high, "1,2–2,0 m")
            }
        } else if initial.pointsFile == nil {
            Text("A LiDAR-háttér egy új szkennelés után lesz elérhető ennél a szobánál.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        if searching { ProgressView("Keresés…").font(.footnote) }
        let certain = (room.suggestions ?? []).filter(\.isCertain)
        if !certain.isEmpty {
            Button("Összes biztos elfogadása (\(certain.count))", systemImage: "checkmark.circle") { accept(certain) }
                .buttonStyle(.borderedProminent)
        }
    }

    private func legend(_ color: SIMD3<Double>, _ text: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(Color(red: color.x, green: color.y, blue: color.z)).frame(width: 10, height: 10)
            Text(text).font(.caption)
        }
    }

    private func cornerPanel(_ k: Int) -> some View {
        VStack(spacing: 10) {
            HStack {
                Text("\(k + 1). sarok").font(.headline)
                Spacer()
                stepPicker
            }
            changeRows([(k + room.walls.count - 1) % room.walls.count, k])
            HStack(spacing: 12) {
                arrow("arrow.left", "balra") { nudge(k, -1, 0) }
                arrow("arrow.up", "fel") { nudge(k, 0, -1) }
                arrow("arrow.down", "le") { nudge(k, 0, 1) }
                arrow("arrow.right", "jobbra") { nudge(k, 1, 0) }
            }
            Button("Sarok törlése", systemImage: "trash", role: .destructive) {
                if apply(Self.invalid, { $0.removeCorner(k) }) { selection = nil }
            }
            .buttonStyle(.bordered)
        }
    }

    private func changeRows(_ walls: [Int]) -> some View {
        let changes = WallChange.all(initial, room)
        let shown = walls.compactMap { i in changes.first { $0.id == room.walls[i].id && $0.changed } }
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(shown) { WallChangeRow(change: $0, fine: fine) }
            if abs(room.area - initial.area) >= 0.005 { AreaChangeRow(old: initial.area, new: room.area) }
        }
        .font(.footnote.monospacedDigit())
    }

    private func wallPanel(_ i: Int, _ t: Double) -> some View {
        VStack(spacing: 10) {
            HStack {
                Text("\(i + 1). fal · \(Format.precise(room.wallLength(i)))").font(.headline).monospacedDigit()
                Spacer()
                stepPicker
            }
            changeRows([(i + room.walls.count - 1) % room.walls.count, i, (i + 1) % room.walls.count])
            HStack(spacing: 12) {
                arrow("minus", "Fal befelé") { moveWall(i, by: -step) }
                arrow("plus", "Fal kifelé") { moveWall(i, by: step) }
                Button("Eltolás cm-ben") { shiftText = ""; showShift = true }.buttonStyle(.bordered).controlSize(.large)
            }
            ViewThatFits(in: .horizontal) {
                HStack { wallButtons(i, t) }
                VStack { wallButtons(i, t) }
            }
            .buttonStyle(.bordered)
        }
    }

    @ViewBuilder private func wallButtons(_ i: Int, _ t: Double) -> some View {
        Button("Új sarok", systemImage: "plus.circle") {
            var r = room
            let at = max(0.02, min(room.wallLength(i) - 0.02, t))
            guard let k = r.insertCorner(onWall: i, at: at) else { show(Self.invalid); return }
            let old = room
            room = r
            record(old)
            selection = .corner(k)
        }
        Button("Beugrás / pillér", systemImage: "square.split.bottomrightquarter") { sheet = .jog }
        Button("Falfülke", systemImage: "rectangle.inset.bottomright.filled") { sheet = .niche }
    }

    private func suggestionPanel(_ s: DetailSuggestion) -> some View {
        VStack(spacing: 10) {
            Text(s.title).font(.headline).multilineTextAlignment(.center)
            Text(s.subtitle).font(.footnote).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button("Elfogadás", systemImage: "checkmark") { accept([s]) }.buttonStyle(.borderedProminent)
                Button("Elvetés", systemImage: "xmark") {
                    apply("") { $0.suggestions?.removeAll { $0.id == s.id }; return true }
                    selection = nil
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.large)
        }
    }

    private var stepPicker: some View {
        Picker("Lépésköz", selection: $step) {
            Text("1 cm").tag(0.01)
            Text("1 mm").tag(0.001)
        }
        .pickerStyle(.segmented)
        .frame(width: 130)
    }

    private func arrow(_ image: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: image).frame(width: 28, height: 28) }
            .buttonStyle(.bordered)
            .buttonRepeatBehavior(.enabled)
            .accessibilityLabel(label)
    }
}

/// Minden megváltozott fal; a „Kész” előtt megerősítésre is ez szolgál.
private struct ChangesSheet: View {
    enum Mode: String, Identifiable { case info, confirm; var id: String { rawValue } }
    let mode: Mode
    let old: Room, new: Room
    let onSave: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                let changes = WallChange.between(old, new)
                Section("Falak") {
                    ForEach(changes) { WallChangeRow(change: $0, fine: true) }
                    if changes.isEmpty { Text("A falak hossza nem változott.").foregroundStyle(.secondary) }
                }
                Section("Szoba") {
                    AreaChangeRow(old: old.area, new: new.area)
                    if old.openings.count != new.openings.count {
                        Text("Nyílások és falfülkék: \(old.openings.count) → \(new.openings.count)")
                    }
                }
            }
            .font(.subheadline.monospacedDigit())
            .navigationTitle("Változások")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(mode == .confirm ? "Vissza" : "Bezárás") { dismiss() } }
                if mode == .confirm { ToolbarItem(placement: .confirmationAction) { Button("Mentés", action: onSave) } }
            }
        }
    }
}

/// Kétujjas nagyítás és mozgatás UIKit-felismerővel: a SwiftUI nagyítása nem adja meg az ujjak mozgó középpontját.
private struct TwoFingerGesture: UIGestureRecognizerRepresentable {
    enum Kind { case pinch, pan }
    let kind: Kind
    let action: (UIGestureRecognizer) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }
    func makeUIGestureRecognizer(context: Context) -> UIGestureRecognizer {
        let g: UIGestureRecognizer
        if kind == .pinch { g = UIPinchGestureRecognizer() }
        else {
            let pan = UIPanGestureRecognizer()
            pan.minimumNumberOfTouches = 2; pan.maximumNumberOfTouches = 2
            g = pan
        }
        g.delegate = context.coordinator
        return g
    }
    func handleUIGestureRecognizerAction(_ recognizer: UIGestureRecognizer, context: Context) { action(recognizer) }
}

/// Beugrás/pillér vagy falfülke méretei centiméterben.
private struct DetailSheet: View {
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

    static func number(_ s: String) -> Double? {
        Double(s.replacingOccurrences(of: ",", with: ".").filter { !$0.isWhitespace }).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }

    private var value: Value? {
        guard let s = Self.number(start), let w = Self.number(width), let d = Self.number(depth),
              w >= 1, d >= 1, d <= 500, s + w <= wallLength * 100 + 0.2 else { return nil }
        if kind == .jog { return .jog(start: s / 100, width: w / 100, depth: (outward ? d : -d) / 100) }
        guard let p = Self.number(sill), let h = Self.number(height), h >= 1, p + h <= 1000 else { return nil }
        return .niche(start: s / 100, sill: p / 100, width: w / 100, height: h / 100, depth: d / 100)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if kind == .jog {
                        Picker("Irány", selection: $outward) {
                            Text("Beugrás a falba").tag(true)
                            Text("Pillér a szobába").tag(false)
                        }
                        .pickerStyle(.segmented)
                    }
                    DecimalField(title: "Távolság a fal elejétől", text: $start, unit: "cm")
                    if kind == .niche { DecimalField(title: "Alja a padlótól", text: $sill, unit: "cm") }
                    DecimalField(title: "Szélesség", text: $width, unit: "cm")
                    if kind == .niche { DecimalField(title: "Magasság", text: $height, unit: "cm") }
                    DecimalField(title: "Mélység", text: $depth, unit: "cm")
                } footer: {
                    Text("A fal hossza \(Format.number(wallLength * 100, 1)) cm. A fal eleje a kisebb sorszámú sarok (az utolsó falnál az utolsó sarok).")
                    if value == nil { Text("Ellenőrizd az értékeket: a részletnek el kell férnie a falon.").foregroundStyle(.red) }
                }
            }
            .navigationTitle(kind == .jog ? "Beugrás / pillér" : "Falfülke")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Mégse") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Hozzáadás") { if let value { onAdd(value); dismiss() } }.disabled(value == nil)
                }
            }
        }
    }
}
