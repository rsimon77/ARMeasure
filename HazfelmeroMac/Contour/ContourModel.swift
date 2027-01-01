import AppKit
import FloorPlanKit
import Observation
import SwiftUI

/// A Kontúr lap állapota és műveletei. A nézet és az egéresemények csak ezt hívják.
@MainActor @Observable
final class ContourModel {
    /// Azonosítókkal, hogy visszavonás és átrajzolás után is ugyanarra mutasson. A sarok a belőle induló falé.
    enum Selection: Hashable {
        case corner(UUID), wall(UUID, at: Double), opening(UUID), furniture(UUID), suggestion(UUID)
    }
    enum Hit: Equatable {
        case corner(Int), wall(Int, at: Double), openingEnd(UUID, start: Bool), opening(UUID)
        case furniture(UUID), resize(UUID, sx: Double, sy: Double), rotate(UUID), suggestion(UUID), empty
    }
    private struct Drag {
        var hit: Hit
        var press: CGPoint
        var start: Room
        var pan: CGSize
        var moved = false
        var panning = false
    }

    @ObservationIgnored let workspace: Workspace
    let projectID: UUID, roomID: UUID
    /// A rajz forgatása; a lap megnyitásától rögzített, hogy a nézet ne ugorjon.
    let turn: Rigid2
    private(set) var fitBounds: Bounds2
    var zoom = 1.0
    var pan = CGSize.zero
    var size = CGSize(width: 800, height: 600)

    var selection: Selection?
    /// Húzás közbeni másolat; csak elengedéskor mentődik.
    private(set) var draft: Room?
    private var drag: Drag?
    var cursor: CGPoint?
    var spaceDown = false
    private(set) var snap = ""
    /// Húzás közben: miért nem követi a kontúr az egeret.
    private(set) var problem: String?
    private(set) var message: String?
    @ObservationIgnored private var messageRound = 0

    private(set) var points: ScanPoints?
    private(set) var underlay: ContourUnderlay?
    private(set) var loading = false
    private(set) var searching = false
    var showLow = true { didSet { buildUnderlay() } }
    var showHigh = true { didSet { buildUnderlay() } }
    var showFurniture = true

    init(workspace: Workspace, projectID: UUID, roomID: UUID) {
        self.workspace = workspace; self.projectID = projectID; self.roomID = roomID
        let room = workspace.store.room(project: projectID, room: roomID)
        let turn = Rigid2(angle: -dominantAngle(room?.scannedCorners ?? []))
        self.turn = turn
        fitBounds = Bounds2((room?.corners ?? []).map(turn.apply))
    }

    // MARK: Állapot

    var stored: Room? { workspace.store.room(project: projectID, room: roomID) }
    var room: Room? { draft ?? stored }
    /// Az első kontúrszerkesztés előtti alak; ehhez képest mutatjuk a változást.
    var base: Room? {
        guard var r = stored else { return nil }
        r.restoreOriginal()
        return r
    }
    var dragStart: Room? { drag?.start }
    var isDragging: Bool { drag?.moved == true && drag?.panning == false }
    var dragHit: Hit? { isDragging ? drag?.hit : nil }

    var projection: ContourProjection {
        ContourProjection(turn: turn, bounds: fitBounds, size: size, padding: 56, zoom: zoom, pan: pan)
    }
    /// A koordináták kezdőpontja: a megnyitáskori befoglaló téglalap bal felső sarka.
    func coordinates(_ p: Vec2) -> Vec2 { turn.apply(p) - fitBounds.min }
    func position(_ q: Vec2) -> Vec2 { projection.unturn(q + fitBounds.min) }

    var cornerIndex: Int? { if case .corner(let id) = selection { room?.wallIndex(id) } else { nil } }
    var wallIndex: Int? { if case .wall(let id, _) = selection { room?.wallIndex(id) } else { nil } }
    var opening: Opening? { if case .opening(let id) = selection { room?.openings.first { $0.id == id } } else { nil } }
    var furniture: Furniture? { if case .furniture(let id) = selection { room?.furniture.first { $0.id == id } } else { nil } }
    var suggestion: DetailSuggestion? { if case .suggestion(let id) = selection { room?.suggestions?.first { $0.id == id } } else { nil } }

    /// A megszűnt elemre mutató kijelölés törlése, és külső változáskor a húzás megszakítása.
    func roomChanged() {
        if let drag, stored != drag.start { cancelDrag() }
        if selection != nil, cornerIndex == nil, wallIndex == nil, opening == nil, furniture == nil, suggestion == nil { selection = nil }
    }

    // MARK: Nézet

    func fit() {
        guard let room else { return }
        fitBounds = Bounds2(room.corners.map(turn.apply)); zoom = 1; pan = .zero
    }

    func magnify(by factor: Double, around p: CGPoint) {
        let fitScale = projection.scale / zoom
        let new = min(max(20, 2000 / fitScale), max(0.25, zoom * factor))
        pan = ContourProjection.pan(pan, zoomedBy: new / zoom, around: p, in: size)
        zoom = new
    }

    func scroll(by d: CGSize) { pan.width += d.width; pan.height += d.height }

    // MARK: Találat

    /// Fogópontok a kijelölt bútorhoz (képernyőn).
    func handles(_ f: Furniture) -> (corners: [(sx: Double, sy: Double, at: CGPoint)], rotate: CGPoint, top: CGPoint) {
        let pr = projection, h = f.size / 2
        let corners = [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)].map { (sx: $0.0, sy: $0.1, at: pr.point(f.world(Vec2($0.0 * h.x, $0.1 * h.y)))) }
        let top = pr.point(f.world(Vec2(0, -h.y))), out = pr.point(f.world(Vec2(0, -h.y - 24 / pr.scale)))
        return (corners, out, top)
    }

    func hit(_ p: CGPoint) -> Hit {
        guard let room else { return .empty }
        let pr = projection, q = pr.plan(p)
        func near(_ a: CGPoint, _ r: Double) -> Bool { hypot(a.x - p.x, a.y - p.y) <= r }
        if showFurniture, let f = furniture {
            let h = handles(f)
            if near(h.rotate, 9) { return .rotate(f.id) }
            if let c = h.corners.first(where: { near($0.at, 8) }) { return .resize(f.id, sx: c.sx, sy: c.sy) }
        }
        if let k = pr.corner(at: p, in: room, radius: 10) { return .corner(k) }
        // Nyílás: a fal vonalán, a két végén fogóval.
        for o in room.openings {
            guard let s = room.openingSpan(o.id) else { continue }
            let a = room.corners[s.wall], u = normalized(room.corners[(s.wall + 1) % room.corners.count] - a)
            let p0 = a + u * s.start, p1 = a + u * s.end
            guard Polygon.distance(q, toSegment: p0, p1) * pr.scale <= 10 else { continue }
            // Rövid nyílásnál a közepe mozgatásra marad.
            let grip = min(9, (s.end - s.start) * pr.scale / 4)
            if near(pr.point(p0), grip) { return .openingEnd(o.id, start: true) }
            if near(pr.point(p1), grip) { return .openingEnd(o.id, start: false) }
            return .opening(o.id)
        }
        if let w = pr.wall(at: p, in: room, radius: 7) { return .wall(w.i, at: w.t) }
        if let s = pr.suggestion(at: p, in: room, radius: 10) { return .suggestion(s.id) }
        if showFurniture, let f = room.furniture.last(where: { $0.contains(q) }) { return .furniture(f.id) }
        return .empty
    }

    private func select(_ hit: Hit) {
        guard let room else { return }
        switch hit {
        case .corner(let k): selection = .corner(room.walls[k].id)
        case .wall(let i, let t): selection = .wall(room.walls[i].id, at: t)
        case .opening(let id), .openingEnd(let id, _): selection = .opening(id)
        case .furniture(let id), .resize(let id, _, _), .rotate(let id): selection = .furniture(id)
        case .suggestion(let id): selection = .suggestion(id)
        case .empty: selection = nil
        }
    }

    // MARK: Egér

    func pressed(_ p: CGPoint, clicks: Int = 1) {
        guard let room = stored else { return }
        cursor = p
        if spaceDown {
            drag = Drag(hit: .empty, press: p, start: room, pan: pan, panning: true)
            return
        }
        let h = hit(p)
        if clicks == 2 {
            drag = nil
            switch h {
            case .wall(let i, let t): insertCorner(wall: i, at: t)
            case .empty, .suggestion: fit()
            default: break
            }
            return
        }
        if h != .empty { select(h) }
        drag = Drag(hit: h, press: p, start: room, pan: pan, panning: h == .empty)
    }

    /// `free`: ⌥ lenyomva, nincs illesztés és milliméteres a lépés.
    func dragged(_ p: CGPoint, free: Bool = false) {
        guard var d = drag else { return }
        cursor = p
        let t = CGSize(width: p.x - d.press.x, height: p.y - d.press.y)
        guard d.moved || hypot(t.width, t.height) > 3 else { return }
        d.moved = true
        drag = d
        if d.panning {
            pan = CGSize(width: d.pan.width + t.width, height: d.pan.height + t.height)
            return
        }
        let pr = projection, start = d.start
        let delta = pr.unturn(Vec2(t.width, t.height) / pr.scale)
        let unit = free || pr.scale >= 400 ? 1000.0 : 100
        func round(_ v: Double) -> Double { (v * unit).rounded() / unit }
        /// Elforgatott (a falakkal párhuzamos) tengelyek szerint kerekített elmozdulás.
        let rounded: Vec2 = { let q = turn.rotate(delta); return pr.unturn(Vec2(round(q.x), round(q.y))) }()
        var r = start
        var failed: String?, key = ""
        switch d.hit {
        case .corner(let k):
            let n = start.corners.count
            var target = start.corners[k] + rounded
            if !free {
                let s = ContourSnap.corner(turn.apply(start.corners[k] + delta), previous: turn.apply(start.corners[(k + n - 1) % n]),
                                           next: turn.apply(start.corners[(k + 1) % n]), points: turnedPoints, tolerance: 8 / pr.scale)
                key = s.key
                let raw = turn.apply(target)
                target = pr.unturn(Vec2(key.contains("x") || key == "r" ? s.point.x : raw.x, key.contains("y") || key == "r" ? s.point.y : raw.y))
            }
            if !r.moveCorner(k, to: target) { failed = cornerProblem(start, k, target) }
        case .wall(let i, _):
            let out = start.outwardNormal(i)
            var by = round(dot(delta, out))
            if !free, let s = wallSnap(start, i, dot(delta, out), tolerance: 8 / pr.scale) { by = s.offset; key = s.key }
            if abs(by) > 1e-9, !r.moveWall(i, by: by) { failed = Self.invalid }
        case .opening(let id):
            guard let s = start.openingSpan(id) else { return }
            var c = round((s.start + s.end) / 2 + dot(delta, wallDirection(start, s.wall)))
            let middle = start.wallLength(s.wall) / 2
            if !free, abs(c - middle) * pr.scale < 8 { c = middle; key = "közép" }
            r.moveOpening(id, center: c)
        case .openingEnd(let id, let isStart):
            guard let s = start.openingSpan(id) else { return }
            r.resizeOpening(id, movingStart: isStart, to: round((isStart ? s.start : s.end) + dot(delta, wallDirection(start, s.wall))))
        case .furniture(let id):
            guard let i = r.furniture.firstIndex(where: { $0.id == id }) else { return }
            r.furniture[i].center += rounded
        case .resize(let id, let sx, let sy):
            guard let i = r.furniture.firstIndex(where: { $0.id == id }) else { return }
            let f = r.furniture[i], corner = f.world(Vec2(sx * f.size.x / 2, sy * f.size.y / 2))
            r.furniture[i].resize(sx: sx, sy: sy, to: corner + delta)
            r.furniture[i].size = Vec2(round(r.furniture[i].size.x), round(r.furniture[i].size.y))
            // A kerekítés után is a szemközti sarok maradjon helyben.
            let fixed = f.world(Vec2(-sx * f.size.x / 2, -sy * f.size.y / 2))
            let now = r.furniture[i].world(Vec2(-sx * r.furniture[i].size.x / 2, -sy * r.furniture[i].size.y / 2))
            r.furniture[i].center += fixed - now
        case .rotate(let id):
            guard let i = r.furniture.firstIndex(where: { $0.id == id }) else { return }
            let v = pr.plan(p) - r.furniture[i].center
            var angle = atan2(v.y, v.x) + .pi / 2
            let step = Double.pi / (free ? 180 : 12)
            angle = ((angle + turn.angle) / step).rounded() * step - turn.angle
            r.furniture[i].angle = atan2(sin(angle), cos(angle))
        case .suggestion, .empty: return
        }
        snap = key
        problem = failed
        if failed == nil { draft = r }
    }

    func released() {
        guard let d = drag else { return }
        drag = nil; snap = ""; problem = nil
        if d.panning {
            if !d.moved { selection = nil }
            return
        }
        guard let new = draft else { return }
        draft = nil
        guard new != d.start else { return }
        let name = switch d.hit {
        case .corner: "Sarok mozgatása"
        case .wall: "Fal eltolása"
        case .opening: "Nyílás mozgatása"
        case .openingEnd: "Nyílás átméretezése"
        case .resize: "Bútor átméretezése"
        case .rotate: "Bútor forgatása"
        default: "Bútor mozgatása"
        }
        commit(name, new)
    }

    /// Esc: húzás közben visszaáll, különben megszűnik a kijelölés.
    func cancel() {
        if drag != nil { cancelDrag() } else { selection = nil }
    }
    private func cancelDrag() {
        if let drag, drag.panning { pan = drag.pan }
        drag = nil; draft = nil; snap = ""; problem = nil
    }

    @ObservationIgnored private var turnedPoints: [Vec2] = []

    private func wallDirection(_ r: Room, _ i: Int) -> Vec2 { normalized(r.corners[(i + 1) % r.corners.count] - r.corners[i]) }

    private func wallSnap(_ r: Room, _ i: Int, _ d: Double, tolerance: Double) -> (offset: Double, key: String)? {
        let c = r.corners, n = c.count, u = wallDirection(r, i), out = r.outwardNormal(i), a = c[i], L = r.wallLength(i)
        let corners = (0..<n).filter { $0 != i && $0 != (i + 1) % n }.map { dot(c[$0] - a, out) }
        // A saját helyzet is csomópont: oda vissza lehessen húzni.
        let lidar = (points?.section(from: 0.3, to: 2) ?? []).compactMap { p -> Double? in
            let t = dot(p - a, u)
            return t > 0.05 && t < L - 0.05 ? dot(p - a, out) : nil
        }
        return ContourSnap.offset(d, corners: corners + [0], points: lidar, tolerance: tolerance)
    }

    // MARK: Műveletek

    nonisolated static let invalid = "Nem lehet: a falak metszenék egymást, vagy egy szomszéd fal eltűnne."

    private func cornerProblem(_ r: Room, _ k: Int, _ target: Vec2) -> String {
        var p = r.scannedCorners
        p[k] += target - r.corners[k]
        return Room.outlineProblem(p).map { "Nem lehet: \($0)." } ?? Self.invalid
    }

    func show(_ text: String) {
        message = text
        messageRound += 1
        let round = messageRound
        AccessibilityNotification.Announcement(text).post()
        Task {
            try? await Task.sleep(for: .seconds(4))
            if round == messageRound { message = nil }
        }
    }

    /// Kész alak mentése egy visszavonási lépésként.
    private func commit(_ name: String, _ new: Room) {
        guard let old = stored, old != new else { return }
        workspace.editRoom(name, project: projectID, room: roomID) { $0 = new }
        guard let now = stored, let base else { return }
        let edited = Set(WallChange.between(old, now).map(\.id))
        guard !edited.isEmpty else { return }
        let lines = WallChange.all(base, now).filter { edited.contains($0.id) }.map { $0.text(fine: true) }
        AccessibilityNotification.Announcement((lines + [WallChange.areaText(base.area, now.area)]).joined(separator: ". ")).post()
    }

    @discardableResult
    func apply(_ name: String, failure: String = ContourModel.invalid, _ change: (inout Room) -> Bool) -> Bool {
        guard var r = stored else { return false }
        guard change(&r) else { show(failure); return false }
        commit(name, r)
        return true
    }

    func insertCorner(wall i: Int, at t: Double) {
        guard let room = stored, room.walls.indices.contains(i) else { return }
        let L = room.wallLength(i), at = max(0.02, min(L - 0.02, (t * 100).rounded() / 100))
        var new: Int?
        if apply("Sarok beszúrása", failure: "Nem lehet: a fal túl rövid az új sarokhoz.", { r in new = r.insertCorner(onWall: i, at: at); return new != nil }),
           let new, let r = stored { selection = .corner(r.walls[new].id) }
    }

    func removeCorner(_ k: Int) {
        let failure = (stored?.corners.count ?? 0) <= 3 ? "Nem lehet: legalább három sarok kell." : Self.invalid
        if apply("Sarok törlése", failure: failure, { $0.removeCorner(k) }) { selection = nil }
    }

    func moveCorner(_ k: Int, to p: Vec2) {
        guard let r = stored, r.corners.indices.contains(k) else { return }
        apply("Sarok mozgatása", failure: cornerProblem(r, k, p)) { $0.moveCorner(k, to: p) }
    }

    func moveWall(_ i: Int, by d: Double) { apply("Fal eltolása") { $0.moveWall(i, by: d) } }

    func setWallLength(_ i: Int, _ v: Double, movingStart: Bool) {
        apply("Falhossz beírása", failure: "Nem lehet ezt a hosszt beállítani: a falak metszenék egymást.") {
            $0.setWallLength(i, to: v, movingStart: movingStart)
        }
    }

    func delete() {
        if let k = cornerIndex { removeCorner(k) }
        else if let o = opening {
            apply("\(o.kind.title) törlése") { $0.openings.removeAll { $0.id == o.id }; return true }
            selection = nil
        } else if let f = furniture {
            apply("Bútor törlése") { $0.furniture.removeAll { $0.id == f.id }; return true }
            selection = nil
        } else if let s = suggestion { reject(s) }
        else if wallIndex != nil { show("Falat nem lehet törölni; töröld az egyik sarkát.") }
    }

    /// Nyílbillentyű: `x`, `y` a képernyő iránya, `step` méterben.
    func nudge(_ x: Double, _ y: Double, step: Double) {
        guard drag == nil, let r = stored else { return }
        let dir = projection.unturn(Vec2(x, y))
        if let k = cornerIndex {
            moveCorner(k, to: r.corners[k] + dir * step)
        } else if let i = wallIndex {
            // A fallal párhuzamos nyíl nem csinál semmit.
            let c = dot(dir, r.outwardNormal(i))
            if abs(c) > 0.5 { moveWall(i, by: c > 0 ? step : -step) }
        } else if let o = opening, let s = r.openingSpan(o.id) {
            let c = dot(dir, wallDirection(r, s.wall))
            if abs(c) > 0.5 { apply("Nyílás mozgatása") { $0.moveOpening(o.id, center: (s.start + s.end) / 2 + (c > 0 ? step : -step)) } }
        } else if let f = furniture {
            editFurniture("Bútor mozgatása", f.id) { $0.center += dir * step }
        } else {
            scroll(by: CGSize(width: -x * 40, height: -y * 40))
        }
    }

    // MARK: Nyílások és bútorok

    func addOpening(_ kind: Opening.Kind, wall i: Int, at t: Double) {
        var id: UUID?
        if apply("\(kind.title) hozzáadása", failure: "Ez a fal túl rövid nyíláshoz.", { r in id = r.addOpening(kind, wall: i, at: t); return id != nil }),
           let id { selection = .opening(id) }
    }

    func editOpening(_ name: String, _ id: UUID, _ change: (inout Opening) -> Void) {
        apply(name) { r in
            guard let k = r.openings.firstIndex(where: { $0.id == id }) else { return false }
            change(&r.openings[k])
            // A szélesebb nyílás is maradjon a falon.
            guard let i = r.wallIndex(r.openings[k].wallID) else { return false }
            r.openings[k].width = min(r.openings[k].width, r.wallLength(i))
            return r.moveOpening(id, center: r.openings[k].position * r.wallLength(i))
        }
    }

    static let furnitureKinds: [(name: String, size: Vec2, height: Double)] = [
        ("Ágy", Vec2(1.6, 2), 0.5), ("Asztal", Vec2(1.2, 0.8), 0.75), ("Fotel", Vec2(0.8, 0.85), 0.9), ("Gardróbszekrény", Vec2(1.5, 0.6), 2.2),
        ("Hűtő", Vec2(0.6, 0.65), 1.8), ("Íróasztal", Vec2(1.2, 0.6), 0.75), ("Kád", Vec2(1.7, 0.75), 0.6), ("Kanapé", Vec2(2, 0.9), 0.85),
        ("Kandalló", Vec2(1, 0.5), 1.1), ("Könyvespolc", Vec2(0.8, 0.3), 2), ("Lépcső", Vec2(0.9, 2.5), 1.5), ("Mosdó/mosogató", Vec2(0.6, 0.5), 0.85),
        ("Mosogatógép", Vec2(0.6, 0.6), 0.85), ("Mosógép/szárító", Vec2(0.6, 0.6), 0.85), ("Sütő", Vec2(0.6, 0.6), 0.85), ("Szék", Vec2(0.45, 0.5), 0.9),
        ("Szekrény", Vec2(0.8, 0.45), 1), ("Televízió", Vec2(1.2, 0.1), 0.7), ("Tűzhely", Vec2(0.6, 0.6), 0.85), ("WC", Vec2(0.4, 0.65), 0.8),
        ("Tárgy", Vec2(0.5, 0.5), 0.5),
    ]

    /// `p` nélkül a szoba közepére kerül.
    func addFurniture(_ name: String, at p: Vec2? = nil) {
        guard let r = stored else { return }
        let kind = Self.furnitureKinds.first { $0.name == name }
        let f = Furniture(name: name, center: p ?? Polygon.labelPoint(r.corners), size: kind?.size ?? Vec2(0.5, 0.5),
                          angle: -turn.angle, height: kind?.height ?? 0.5)
        showFurniture = true
        apply("Bútor hozzáadása") { $0.furniture.append(f); return true }
        selection = .furniture(f.id)
    }

    func editFurniture(_ name: String, _ id: UUID, _ change: (inout Furniture) -> Void) {
        apply(name) { r in
            guard let i = r.furniture.firstIndex(where: { $0.id == id }) else { return false }
            change(&r.furniture[i])
            return true
        }
    }

    // MARK: Javaslatok

    func accept(_ list: [DetailSuggestion]) {
        var failed = 0
        apply(list.count == 1 ? "Javaslat elfogadása" : "Javaslatok elfogadása") { r in
            for s in list where !r.accept(s) { failed += 1 }
            return true
        }
        if failed > 0 { show(Self.invalid) }
        roomChanged()
    }

    func reject(_ s: DetailSuggestion) {
        apply("Javaslat elvetése") { $0.suggestions?.removeAll { $0.id == s.id }; return true }
        roomChanged()
    }

    func restoreOriginal() {
        apply("Eredeti visszaállítása") { $0.restoreOriginal(); return true }
        roomChanged()
    }

    func search() {
        guard let points, let current = stored, !searching else { return }
        searching = true
        Task {
            let found = await Task.detached(priority: .userInitiated) { DetailDetector.detect(current, points: points) }.value
            searching = false
            // Közben történt szerkesztés után a régi alakra számolt eredmény nem érvényes.
            guard current == stored else { show("A szoba közben megváltozott; keress újra."); return }
            apply("Részletek keresése") { $0.suggestions = found.isEmpty ? nil : found; return true }
            show(found.isEmpty ? "Nem találtam újabb részletet." : "\(found.count) javaslat.")
        }
    }

    // MARK: LiDAR

    func load() async {
        points = nil; underlay = nil; turnedPoints = []
        guard let file = stored?.pointsFile else { return }
        let url = workspace.store.captureURL(project: projectID, file: file)
        loading = true
        defer { loading = false }
        points = await Task.detached(priority: .userInitiated) { (try? Data(contentsOf: url)).flatMap { ScanPoints(data: $0) } }.value
        if let points { turnedPoints = points.section(from: 0.3, to: 2).map(turn.apply); buildUnderlay() }
        else { show("A mentett LiDAR-pontok nem olvashatók be.") }
    }

    private func buildUnderlay() {
        guard let points, let room = stored else { return }
        underlay = ContourUnderlay(points, around: room.corners, turn: turn, showLow: showLow, showHigh: showHigh)
    }

    // MARK: Helyi menü

    struct MenuItem {
        var title: String
        var action: (() -> Void)?
        var children: [MenuItem] = []
        static var separator: MenuItem { MenuItem(title: "-") }
    }

    var furnitureMenu: [String] { Self.furnitureKinds.map(\.name) }

    func menu(at p: CGPoint) -> [MenuItem] {
        guard let room = stored, drag == nil else { return [] }
        let h = hit(p), q = projection.plan(p)
        select(h)
        func item(_ title: String, _ action: @escaping () -> Void) -> MenuItem { MenuItem(title: title, action: action) }
        func addFurnitureMenu() -> MenuItem {
            MenuItem(title: "Bútor hozzáadása", children: furnitureMenu.map { name in item(name) { [weak self] in self?.addFurniture(name, at: q) } })
        }
        switch h {
        case .corner(let k):
            return [item("Sarok törlése") { [weak self] in self?.removeCorner(k) }]
        case .wall(let i, let t):
            return Opening.Kind.allCases.map { kind in item("\(kind.title) ide") { [weak self] in self?.addOpening(kind, wall: i, at: t) } }
                + [.separator, item("Sarok beszúrása ide") { [weak self] in self?.insertCorner(wall: i, at: t) }]
        case .opening(let id), .openingEnd(let id, _):
            return [MenuItem(title: "Típus", children: Opening.Kind.allCases.map { kind in
                item(kind.title) { [weak self] in self?.editOpening("Nyílás típusa", id) { o in
                    o.kind = kind; o.depth = kind == .niche ? o.depth ?? 0.15 : nil } }
            }), item("Középre a falon") { [weak self] in
                guard let s = room.openingSpan(id) else { return }
                self?.apply("Nyílás mozgatása") { $0.moveOpening(id, center: room.wallLength(s.wall) / 2) }
            }, .separator, item("Törlés") { [weak self] in self?.delete() }]
        case .furniture(let id), .resize(let id, _, _), .rotate(let id):
            return [item("Forgatás 90°-kal") { [weak self] in self?.editFurniture("Bútor forgatása", id) { $0.angle += .pi / 2 } },
                    MenuItem(title: "Típus", children: furnitureMenu.map { name in
                        item(name) { [weak self] in self?.editFurniture("Bútor típusa", id) { $0.name = name } }
                    }),
                    item("Kettőzés") { [weak self] in
                        guard let self, var f = room.furniture.first(where: { $0.id == id }) else { return }
                        f.id = UUID(); f.center += projection.unturn(Vec2(0.2, 0.2))
                        apply("Bútor kettőzése") { $0.furniture.append(f); return true }
                        selection = .furniture(f.id)
                    }, .separator, item("Törlés") { [weak self] in self?.delete() }]
        case .suggestion(let id):
            guard let s = room.suggestions?.first(where: { $0.id == id }) else { return [] }
            return [item("Elfogadás") { [weak self] in self?.accept([s]) }, item("Elvetés") { [weak self] in self?.reject(s) }]
        case .empty:
            return [addFurnitureMenu(), .separator, item("Teljes nézet") { [weak self] in self?.fit() }]
        }
    }
}
