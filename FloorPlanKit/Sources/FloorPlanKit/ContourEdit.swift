import Foundation

/// A kontúr szerkesztése. Minden művelet érvénytelen eredménynél változatlanul hagyja a szobát és hamisat ad,
/// sikernél a végén lefuttatja a kiegyenlítést (`Adjustment.apply`), az első előtt pedig elmenti az `original` alakot.
public extension Room {
    /// `p` a kiegyenlített (`corners`) koordinátákban.
    @discardableResult mutating func moveCorner(_ k: Int, to p: Vec2) -> Bool {
        guard corners.indices.contains(k), p.x.isFinite, p.y.isFinite else { return false }
        var o = draft()
        o.points[k] += p - corners[k]
        return commit(o)
    }

    /// Új sarok a falon, `t` méterre a fal kezdetétől; a sarok sorszámát adja vissza.
    @discardableResult mutating func insertCorner(onWall i: Int, at t: Double) -> Int? {
        guard walls.indices.contains(i), wallLength(i) > 0 else { return nil }
        let f = t / wallLength(i)
        guard f > 0, f < 1 else { return nil }
        var o = draft()
        let a = o.points[i], b = o.points[(i + 1) % o.points.count]
        o.replace(wall: i, with: [a, a + (b - a) * f, b])
        return commit(o) ? i + 1 : nil
    }

    @discardableResult mutating func removeCorner(_ k: Int) -> Bool {
        let n = scannedCorners.count
        guard n > 3, (0..<n).contains(k) else { return false }
        var o = draft()
        let prev = (k + n - 1) % n
        let keep = scannedWallLength(prev) >= scannedWallLength(k) ? prev : k
        var merged = walls[keep]
        merged.quality = nil
        merged.isVirtual = walls[prev].isVirtual && walls[k].isVirtual
        o.walls[prev] = merged
        o.pieces[walls[prev].id] = [merged.id]; o.pieces[walls[k].id] = [merged.id]
        o.points.remove(at: k); o.walls.remove(at: k); o.source.remove(at: k)
        return commit(o)
    }

    /// Párhuzamos eltolás; pozitív = kifelé. A szomszéd falak a saját egyenesükön nyúlnak vagy rövidülnek.
    @discardableResult mutating func moveWall(_ i: Int, by d: Double) -> Bool {
        let n = scannedCorners.count
        guard walls.indices.contains(i), d.isFinite else { return false }
        var o = draft()
        let a = scannedCorners[i], b = scannedCorners[(i + 1) % n], u = normalized(b - a), shift = Vec2(u.y, -u.x) * d
        let before = a - scannedCorners[(i + n - 1) % n], after = scannedCorners[(i + 2) % n] - b
        let p = intersect(scannedCorners[(i + n - 1) % n], before, a + shift, u)
        let q = intersect(b, after, a + shift, u)
        // Párhuzamos szomszédnál nincs metszéspont: a sarok marad, és egy lépcső kerül be.
        var chain = [p ?? a + shift, q ?? b + shift]
        if p == nil { chain.insert(a, at: 0) }
        if q == nil { chain.append(b) }
        guard dot(chain[p == nil ? 2 : 1] - chain[p == nil ? 1 : 0], u) > 0 else { return false }
        o.points[i] = chain[0]; o.points[(i + 1) % n] = chain[chain.count - 1]
        o.replace(wall: i, with: chain, main: p == nil ? 1 : 0)
        // A szomszéd fal nem fordulhat át.
        guard p == nil || dot(p! - scannedCorners[(i + n - 1) % n], before) > 0,
              q == nil || dot(scannedCorners[(i + 2) % n] - q!, after) > 0 else { return false }
        return commit(o)
    }

    /// Derékszögű beugrás; `depth` pozitív = kifelé (beugrás a falba), negatív = befelé (pillér).
    @discardableResult mutating func addJog(onWall i: Int, start: Double, width: Double, depth: Double) -> Bool {
        guard walls.indices.contains(i), wallLength(i) > 0 else { return false }
        let k = scannedWallLength(i) / wallLength(i)
        return jog(i, start * k, width * k, depth)
    }

    /// Javaslat elfogadása: a kontúrba vagy falfülkeként a nyílások közé kerül, és kikerül a `suggestions` közül.
    @discardableResult mutating func accept(_ s: DetailSuggestion) -> Bool {
        let n = scannedCorners.count, m = (s.a + s.b) / 2, dir = normalized(s.b - s.a)
        var best: (i: Int, dist: Double, t0: Double, t1: Double)?
        for i in 0..<n {
            let a = scannedCorners[i], L = scannedWallLength(i), u = normalized(scannedCorners[(i + 1) % n] - a)
            guard abs(cross(u, dir)) < 0.17 else { continue }
            let t0 = min(dot(s.a - a, u), dot(s.b - a, u)), t1 = max(dot(s.a - a, u), dot(s.b - a, u))
            let dist = abs(cross(m - a, u))
            guard dist < 0.1, t0 > -0.05, t1 < L + 0.05, dist < (best?.dist ?? .infinity) else { continue }
            best = (i, dist, max(0, t0), min(L, t1))
        }
        guard let w = best, w.t1 > w.t0, s.depth > 0 else { return false }
        if s.kind == .niche {
            let outline = currentOutline
            openings.append(Opening(kind: .niche, wallID: walls[w.i].id, position: (w.t0 + w.t1) / 2 / scannedWallLength(w.i),
                                    width: w.t1 - w.t0, height: s.height, sill: s.sill, depth: s.depth))
            if original == nil { original = outline }
        } else if !jog(w.i, w.t0, w.t1 - w.t0, s.kind == .recess ? s.depth : -s.depth) {
            return false
        }
        suggestions?.removeAll { $0.id == s.id }
        return true
    }

    /// Vissza az első szerkesztés előtti alakra.
    mutating func restoreOriginal() {
        guard let o = original else { return }
        scannedCorners = o.corners; corners = o.corners; walls = o.walls
        openings = o.openings; measurements = o.measurements; suggestions = o.suggestions
        original = nil
        Adjustment.apply(to: &self)
    }
}

/// A szerkesztett kontúr, az előzőhöz való megfeleltetéssel.
private struct Draft {
    var points: [Vec2], walls: [Wall]
    /// Az új sarok régi sorszáma; új saroknál nil.
    var source: [Int?]
    /// Régi fal -> a belőle lett fal(ak).
    var pieces: [UUID: [UUID]]

    /// Az `i` falat a `chain` töröttvonalra cseréli (a két vége az `i` és `i+1` sarok).
    /// A `main` (vagy a leghosszabb) darab őrzi meg az azonosítót.
    mutating func replace(wall i: Int, with chain: [Vec2], main: Int? = nil) {
        let old = walls[i], count = chain.count - 1
        let keep = main ?? (0..<count).max { length(chain[$0 + 1] - chain[$0]) < length(chain[$1 + 1] - chain[$1]) }!
        let new = (0..<count).map { j -> Wall in
            if j == keep { return count == 1 ? old : Wall(id: old.id, isVirtual: old.isVirtual, quality: old.quality) }
            return Wall(isVirtual: old.isVirtual)
        }
        walls.replaceSubrange(i...i, with: new)
        points.insert(contentsOf: chain[1..<count], at: i + 1)
        source.insert(contentsOf: [Int?](repeating: nil, count: count - 1), at: i + 1)
        pieces[old.id] = new.map(\.id)
    }
}

private extension Room {
    var currentOutline: RoomOutline {
        RoomOutline(corners: scannedCorners, walls: walls, openings: openings, measurements: measurements, suggestions: suggestions)
    }

    func draft() -> Draft {
        Draft(points: scannedCorners, walls: walls, source: scannedCorners.indices.map { $0 },
              pieces: Dictionary(walls.map { ($0.id, [$0.id]) }, uniquingKeysWith: { a, _ in a }))
    }

    static func isValid(_ p: [Vec2]) -> Bool { Room.outlineProblem(p) == nil }

    mutating func jog(_ i: Int, _ start: Double, _ width: Double, _ depth: Double) -> Bool {
        let n = scannedCorners.count, L = scannedWallLength(i)
        guard start.isFinite, width >= 0.01, abs(depth) >= 0.01, start >= -0.03, start + width <= L + 0.03 else { return false }
        let atStart = start <= 0.03, atEnd = L - start - width <= 0.03
        if atStart, atEnd { return moveWall(i, by: depth) }
        let a = scannedCorners[i], b = scannedCorners[(i + 1) % n], u = normalized(b - a), shift = Vec2(u.y, -u.x) * depth
        let s = a + u * start, e = a + u * (start + width)
        var o = draft()
        var chain = [a]
        if atStart, let c = intersect(scannedCorners[(i + n - 1) % n], a - scannedCorners[(i + n - 1) % n], a + shift, u) {
            // A sarokban kezdődik: a szomszéd fal nyúlik vagy rövidül.
            guard dot(c - scannedCorners[(i + n - 1) % n], a - scannedCorners[(i + n - 1) % n]) > 0 else { return false }
            chain = [c]
        } else {
            if !atStart { chain.append(s) }
            chain.append((atStart ? a : s) + shift)
        }
        if atEnd, let c = intersect(b, scannedCorners[(i + 2) % n] - b, a + shift, u) {
            guard dot(scannedCorners[(i + 2) % n] - c, scannedCorners[(i + 2) % n] - b) > 0 else { return false }
            chain.append(c)
        } else {
            chain.append((atEnd ? b : e) + shift)
            if !atEnd { chain.append(e) }
            chain.append(b)
        }
        o.points[i] = chain[0]; o.points[(i + 1) % n] = chain[chain.count - 1]
        o.replace(wall: i, with: chain)
        return commit(o)
    }

    /// Ellenőrzi és átveszi a szerkesztett kontúrt: mérések, átlók és nyílások átvezetése, kiegyenlítés.
    mutating func commit(_ o: Draft) -> Bool {
        guard Room.isValid(o.points) else { return false }
        let outline = currentOutline
        var r = self
        r.scannedCorners = o.points; r.corners = o.points; r.walls = o.walls
        var newIndex: [Int: Int] = [:]
        for (new, old) in o.source.enumerated() { if let old { newIndex[old] = new } }
        // Csak a változatlan hosszúságú szakasz mérése maradhat, különben a kiegyenlítés a szerkesztés ellen dolgozna.
        r.measurements = measurements.compactMap { m in
            var m = m
            switch m.target {
            case .wall(let id):
                guard let i = wallIndex(id), let j = r.wallIndex(id),
                      abs(scannedWallLength(i) - r.scannedWallLength(j)) < 1e-4 else { return nil }
            case .diagonal(let i, let j):
                guard let x = newIndex[i], let y = newIndex[j],
                      abs(length(scannedCorners[j] - scannedCorners[i]) - length(o.points[y] - o.points[x])) < 1e-4 else { return nil }
                m.target = .diagonal(x, y)
            }
            return m
        }
        // A nyílások a régi helyükre (kiegyenlített koordináták) kerülnek az új falakon.
        let places = openings.map { op -> (op: Opening, p: Vec2, u: Vec2)? in
            guard let i = wallIndex(op.wallID) else { return nil }
            let a = corners[i], b = corners[(i + 1) % corners.count]
            return (op, a + (b - a) * op.position, normalized(b - a))
        }
        Adjustment.apply(to: &r)
        let c = r.corners, n = c.count
        r.openings = places.compactMap { place in
            guard let (op, p, u) = place else { return nil }
            var best: (score: Double, wall: UUID, position: Double)?
            let ids = o.pieces[op.wallID] ?? []
            for id in ids {
                guard let i = r.wallIndex(id) else { continue }
                let a = c[i], d = c[(i + 1) % n] - a, l = length(d)
                guard l > 0 else { continue }
                // Feldarabolt falnál a párhuzamos darabok közül a közepét tartalmazó.
                if ids.count > 1, abs(cross(u, d / l)) > 0.5 { continue }
                let t0 = dot(a - p, u), t1 = dot(a + d - p, u)
                let along = max(0, min(t0, t1), -max(t0, t1))
                let score = along * 100 + Polygon.distance(p, toSegment: a, a + d)
                if score < (best?.score ?? .infinity) { best = (score, id, min(1, max(0, dot(p - a, d) / (l * l)))) }
            }
            guard let best else { return nil }
            var moved = op
            moved.wallID = best.wall; moved.position = best.position
            return moved
        }
        if r.original == nil { r.original = outline }
        self = r
        return true
    }
}

// MARK: Pontos értékek, nyílások, bútorok

public extension Room {
    /// Miért nem lehet ez a kontúr; nil, ha rendben van.
    static func outlineProblem(_ p: [Vec2]) -> String? {
        let n = p.count
        guard n >= 3 else { return "legalább három sarok kell" }
        guard p.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return "érvénytelen koordináta" }
        guard !Polygon.selfIntersects(p) else { return "a falak metszenék egymást" }
        guard Polygon.signedArea(p) > 1e-4 else { return "a szoba kifordulna vagy eltűnne a területe" }
        for i in 0..<n {
            if length(p[(i + 1) % n] - p[i]) < 0.01 - 1e-9 { return "egy fal 1 cm-nél rövidebb lenne" }
            // Érintkezés vagy visszahajtás: sarok egy nem hozzá tartozó élen.
            for k in 0..<n where k != i && k != (i + 1) % n {
                if Polygon.distance(p[k], toSegment: p[i], p[(i + 1) % n]) < 0.001 { return "egy sarok egy másik falhoz érne" }
            }
        }
        return nil
    }

    /// A fal pontos hossza: a `movingStart` szerinti végén lévő szomszéd fal tolódik el párhuzamosan.
    @discardableResult mutating func setWallLength(_ i: Int, to value: Double, movingStart: Bool = false) -> Bool {
        let n = corners.count
        guard walls.indices.contains(i), value.isFinite, value >= 0.01 else { return false }
        if abs(value - wallLength(i)) < 1e-9 { return true }
        let j = movingStart ? (i + n - 1) % n : (i + 1) % n
        var r = self
        // A kiegyenlítés miatt egy lépés nem mindig pontos: néhány ráközelítés.
        for _ in 0..<6 {
            let delta = value - r.wallLength(i)
            if abs(delta) < 1e-6 { break }
            let c = r.scannedCorners
            let u = normalized(c[(i + 1) % n] - c[i]), v = normalized(c[(j + 1) % n] - c[j])
            let k = dot(movingStart ? -u : u, Vec2(v.y, -v.x))
            // Közel párhuzamos szomszédnál csak a sarok mozdul a fal irányában.
            let ok = abs(k) > 0.26 ? r.moveWall(j, by: delta * k)
                : r.moveCorner(movingStart ? i : j, to: r.corners[movingStart ? i : j] + normalized(r.corners[(i + 1) % n] - r.corners[i]) * (movingStart ? -delta : delta))
            guard ok, r.corners.count == n else { return false }
        }
        guard abs(value - r.wallLength(i)) < 0.0005 else { return false }
        self = r
        return true
    }

    /// Falfülke adott helyen; `start` a fal elejétől, a kiegyenlített hosszon mérve.
    @discardableResult mutating func addNiche(onWall i: Int, start: Double, sill: Double, width: Double, height: Double, depth: Double) -> Bool {
        guard walls.indices.contains(i), wallLength(i) > 0 else { return false }
        let n = scannedCorners.count, a = scannedCorners[i], u = normalized(scannedCorners[(i + 1) % n] - a)
        let k = scannedWallLength(i) / wallLength(i)
        // Javaslatként fogadtatjuk el, így az eredeti alak is elmentődik a visszaállításhoz.
        return accept(DetailSuggestion(kind: .niche, a: a + u * (start * k), b: a + u * ((start + width) * k),
                                       depth: depth, sill: sill, height: height, confidence: 1))
    }

    /// A nyílás két széle méterben a fal elejétől.
    func openingSpan(_ id: UUID) -> (wall: Int, start: Double, end: Double)? {
        guard let o = openings.first(where: { $0.id == id }), let i = wallIndex(o.wallID) else { return nil }
        let m = o.position * wallLength(i)
        return (i, m - o.width / 2, m + o.width / 2)
    }

    static let minOpeningWidth = 0.1

    /// Új nyílás a falon, a `t` (m) köré; a falnál szélesebb nem lehet. A nyílás azonosítóját adja.
    @discardableResult mutating func addOpening(_ kind: Opening.Kind, wall i: Int, at t: Double) -> UUID? {
        guard walls.indices.contains(i) else { return nil }
        let L = wallLength(i)
        guard L >= Room.minOpeningWidth else { return nil }
        let size: (w: Double, h: Double, sill: Double) = switch kind {
        case .door: (0.9, min(2.1, height), 0)
        case .window: (1.2, min(1.3, max(0.3, height - 0.9)), 0.9)
        case .opening: (1.2, min(2.2, height), 0)
        case .niche: (0.4, 0.4, 0.9)
        }
        let w = min(size.w, L), c = min(L - w / 2, max(w / 2, t))
        let o = Opening(kind: kind, wallID: walls[i].id, position: c / L, width: w, height: size.h, sill: size.sill,
                        depth: kind == .niche ? 0.15 : nil)
        openings.append(o)
        return o.id
    }

    /// A nyílás közepét a fal `t` métereéhez teszi; a falon belül marad.
    @discardableResult mutating func moveOpening(_ id: UUID, center t: Double) -> Bool {
        guard let k = openings.firstIndex(where: { $0.id == id }), let i = wallIndex(openings[k].wallID), t.isFinite else { return false }
        let L = wallLength(i), w = min(openings[k].width, L)
        openings[k].position = min(L - w / 2, max(w / 2, t)) / L
        return true
    }

    /// Az egyik szél áthúzása `t` méterre; a másik szél helyben marad.
    @discardableResult mutating func resizeOpening(_ id: UUID, movingStart: Bool, to t: Double) -> Bool {
        guard let s = openingSpan(id), let k = openings.firstIndex(where: { $0.id == id }), t.isFinite else { return false }
        let L = wallLength(s.wall), m = Room.minOpeningWidth
        var a = max(0, s.start), b = min(L, s.end)
        if movingStart { a = max(0, min(t, b - m)) } else { b = min(L, max(t, a + m)) }
        guard b - a >= m - 1e-9 else { return false }
        openings[k].width = b - a; openings[k].position = (a + b) / 2 / L
        return true
    }
}

public extension Furniture {
    /// Alaprajzi pont a bútor saját (elforgatott) rendszerében, a közepétől.
    func local(_ p: Vec2) -> Vec2 { Rigid2(angle: -angle).rotate(p - center) }
    func world(_ q: Vec2) -> Vec2 { center + Rigid2(angle: angle).rotate(q) }
    var outline: [Vec2] {
        let h = size / 2
        return [Vec2(-h.x, -h.y), Vec2(h.x, -h.y), Vec2(h.x, h.y), Vec2(-h.x, h.y)].map(world)
    }
    func contains(_ p: Vec2) -> Bool {
        let q = local(p)
        return abs(q.x) <= size.x / 2 && abs(q.y) <= size.y / 2
    }
    /// Sarokfogóval átméretezés: a szemközti sarok helyben marad. `sx`, `sy` = ±1 a húzott sarok.
    mutating func resize(sx: Double, sy: Double, to p: Vec2) {
        let q = local(p), fixed = Vec2(-sx * size.x / 2, -sy * size.y / 2)
        let w = max(0.05, (q.x - fixed.x) * sx), d = max(0.05, (q.y - fixed.y) * sy)
        center = world(fixed + Vec2(sx * w / 2, sy * d / 2))
        size = Vec2(w, d)
    }
}

// MARK: Illesztés

public enum ContourSnap {
    /// A legsűrűbb 2 cm-es csomó mediánja `near` körül `tolerance`-on belül; kevés pontnál nil.
    public static func densest(_ values: [Double], near: Double, tolerance: Double, minCount: Int = 8) -> Double? {
        let v = values.filter { abs($0 - near) <= tolerance + 0.01 }.sorted()
        var lo = 0, best = (n: 0, lo: 0)
        for hi in v.indices {
            while v[hi] - v[lo] > 0.02 { lo += 1 }
            if hi - lo + 1 > best.n { best = (hi - lo + 1, lo) }
        }
        guard best.n >= minCount else { return nil }
        let m = v[best.lo + best.n / 2]
        return abs(m - near) <= tolerance ? m : nil
    }

    /// Sarok illesztése (a rajz tengelyeihez forgatott koordinátákban): előbb a szomszéd sarkokkal egy vonalba,
    /// a szabad tengelyen LiDAR-felülethez, végül derékszöghöz. A kulcs megmondja, mihez illeszkedett.
    public static func corner(_ p: Vec2, previous a: Vec2, next b: Vec2, points: [Vec2] = [], tolerance: Double) -> (point: Vec2, key: String) {
        var q = p, key = ""
        for (name, v) in [("a", a), ("b", b)] {
            if abs(q.x - v.x) < tolerance, !key.contains("x") { q.x = v.x; key += "x" + name }
            if abs(q.y - v.y) < tolerance, !key.contains("y") { q.y = v.y; key += "y" + name }
        }
        if !points.isEmpty {
            let near = points.filter { abs($0.x - p.x) < 0.4 && abs($0.y - p.y) < 0.4 }
            if !key.contains("x"), let x = densest(near.map(\.x), near: p.x, tolerance: tolerance) { q.x = x; key += "Lx" }
            if !key.contains("y"), let y = densest(near.map(\.y), near: p.y, tolerance: tolerance) { q.y = y; key += "Ly" }
        }
        if key.isEmpty {
            // Ferde falaknál: derékszög a sarokban = a pont az a–b átmérőjű körön van.
            let m = (a + b) / 2, radius = length(b - a) / 2, d = length(q - m)
            if d > 1e-6, abs(d - radius) < tolerance { q = m + (q - m) * (radius / d); key = "r" }
        }
        return (q, key)
    }

    /// Fal eltolásának illesztése: a többi sarok vonalához, majd LiDAR-felülethez; különben nil.
    /// Az értékek a fal mostani vonalától kifelé mért távolságok.
    public static func offset(_ d: Double, corners: [Double], points: [Double], tolerance: Double) -> (offset: Double, key: String)? {
        if let c = corners.min(by: { abs($0 - d) < abs($1 - d) }), abs(c - d) < tolerance { return (c, "tengely") }
        if let l = densest(points, near: d, tolerance: tolerance) { return (l, "LiDAR") }
        return nil
    }
}

// MARK: Változások

/// Egy fal hossza korábban és most; a falakat az azonosítójuk párosítja.
public struct WallChange: Identifiable, Sendable {
    public let id: UUID
    /// A mostani sorszám (megszűnt falnál a régi).
    public let number: Int
    public let old: Double?, new: Double?
    public var changed: Bool {
        guard let old, let new else { return true }
        return abs(new - old) >= 0.0005
    }

    public static func all(_ a: Room, _ b: Room) -> [WallChange] {
        b.walls.enumerated().map { i, w in
            WallChange(id: w.id, number: i + 1, old: a.wallIndex(w.id).map(a.wallLength), new: b.wallLength(i))
        } + a.walls.enumerated().filter { b.wallIndex($0.element.id) == nil }.map { i, w in
            WallChange(id: w.id, number: i + 1, old: a.wallLength(i), new: nil)
        }
    }
    public static func between(_ a: Room, _ b: Room) -> [WallChange] { all(a, b).filter(\.changed) }

    /// „+5 cm”, „−4 mm” vagy „változatlan”.
    public static func difference(_ d: Double, fine: Bool) -> String {
        guard abs(d) >= 0.0005 else { return "változatlan" }
        let sign = d > 0 ? "+" : "−"
        return fine || abs(d) < 0.01 ? "\(sign)\(Format.number(abs(d) * 1000, 0)) mm" : "\(sign)\(Format.number(abs(d) * 100, 0)) cm"
    }
    public static func areaDifference(_ d: Double) -> String {
        abs(d) < 0.005 ? "változatlan" : (d > 0 ? "+" : "−") + Format.area(abs(d))
    }
    public static func areaText(_ old: Double, _ new: Double) -> String {
        "Terület: \(Format.area(old)) → \(Format.area(new)) (\(areaDifference(new - old)))"
    }
    public func values(fine: Bool) -> String {
        let f = fine ? Format.precise : Format.meters
        return switch (old, new) {
        case (let o?, let n?): "\(number). fal: \(f(o)) → \(f(n))"
        case (nil, let n?): "\(number). fal (új): \(f(n))"
        case (let o?, nil): "Régi \(number). fal (megszűnt): \(f(o))"
        default: ""
        }
    }
    public func text(fine: Bool) -> String {
        guard let old, let new else { return values(fine: fine) }
        return "\(values(fine: fine)) (\(Self.difference(new - old, fine: fine)))"
    }
}
