import Foundation

/// Beugrások, pillérek és falfülkék keresése a mentett LiDAR-pontokban.
///
/// Falanként a pontokat (hossz, magasság) rácsba tesszük, cellánként a jellemző síktól mért eltolással; az eltérő,
/// egymással egyező cellák összefüggő foltjai a jelöltek, a szélüket és mélységüket a nyers pontokból pontosítjuk.
/// Az eltolás (`d`) kifelé pozitív.
public enum DetailDetector {
    static let cell = 0.05, reach = 0.8
    static let minDepth = 0.04, minWidth = 0.08, minNicheHeight = 0.15
    /// Ennyire egy másik fal vonalától a pont azé a falé.
    static let cornerClear = 0.035

    struct P { var t: Double, y: Double, d: Double }
    struct Rect { var c0: Int, c1: Int, r0: Int, r1: Int }
    struct Region { var box: Rect, depth: Double, cells: Int }

    /// `room.scannedCorners` a falak alapja; a javaslatok ugyanabban a koordinátarendszerben vannak.
    public static func detect(_ room: Room, points: ScanPoints) -> [DetailSuggestion] {
        let c = room.scannedCorners, n = c.count
        guard n >= 3, room.height > 0.5 else { return [] }
        let edges = (0..<n).map { i -> (a: Vec2, u: Vec2, len: Double) in
            let d = c[(i + 1) % n] - c[i]
            return (c[i], normalized(d), length(d))
        }
        // Pontonként egyszer: melyik fal(ak) szakaszán fekszik (-1: egyiken sem, -2: többön).
        let owner: [Int32] = points.points.map { p in
            let q = Vec2(p.position.x, p.position.z)
            var found: Int32 = -1
            for (i, e) in edges.enumerated() {
                let r = q - e.a
                let t = dot(r, e.u), d = cross(r, e.u)
                if abs(d) < cornerClear, t > -cornerClear, t < e.len + cornerClear { found = found == -1 ? Int32(i) : -2 }
            }
            return found
        }
        var out: [DetailSuggestion] = []
        for i in 0..<n where !room.walls[i].isVirtual && edges[i].len > 0.3 {
            let (a, u, L) = edges[i]
            let normal = Vec2(u.y, -u.x)
            let prev = edges[(i + n - 1) % n], next = edges[(i + 1) % n]
            let holes = room.openings.filter { $0.wallID == room.walls[i].id }.map { o -> (t0: Double, t1: Double, y0: Double, y1: Double) in
                let m = o.position * L
                return (m - o.width / 2 - 0.1, m + o.width / 2 + 0.1, o.sill - 0.1, o.sill + o.height + 0.1)
            }
            var pts: [P] = []
            for (k, p) in points.points.enumerated() {
                let q = Vec2(p.position.x, p.position.z), r = q - a
                let t = dot(r, u), d = dot(r, normal), y = p.position.y
                // A szegélyléc és a mennyezeti díszléc sávja kimarad.
                guard t >= 0, t <= L, abs(d) <= reach, y > 0.1, y < room.height - 0.03 else { continue }
                guard owner[k] == -1 || owner[k] == Int32(i) else { continue }
                if abs(cross(q - prev.a, prev.u)) < cornerClear || abs(cross(q - next.a, next.u)) < cornerClear { continue }
                if holes.contains(where: { t > $0.t0 && t < $0.t1 && y > $0.y0 && y < $0.y1 }) { continue }
                pts.append(P(t: t, y: y, d: d))
            }
            guard pts.count >= 50 else { continue }
            for s in scanWall(&pts, L: L, H: room.height) {
                let t0 = s.t0, t1 = s.t1
                if holes.contains(where: { t1 > $0.t0 && t0 < $0.t1 && s.sill + s.height > $0.y0 && s.sill < $0.y1 }) { continue }
                if s.kind == .projection, overlapsFurniture(room.furniture, a: a + u * t0, u: u, normal: normal, width: t1 - t0, depth: s.depth) { continue }
                out.append(DetailSuggestion(kind: s.kind, a: a + u * t0, b: a + u * t1, depth: s.depth,
                                            sill: s.sill, height: s.height, confidence: s.confidence))
            }
        }
        return deduplicated(out)
    }

    struct Found { var kind: DetailSuggestion.Kind, t0: Double, t1: Double, depth: Double, sill: Double, height: Double, confidence: Double }

    /// Egy fal pontjaiból a részletek. A pontok `d` értékét a fal tényleges síkjához igazítja.
    static func scanWall(_ pts: inout [P], L: Double, H: Double) -> [Found] {
        let nc = max(1, Int((L / cell).rounded(.up))), nr = max(1, Int((H / cell).rounded(.up)))
        var bins = [[Double]](repeating: [], count: nc * nr)
        for p in pts { bins[min(nr - 1, Int(p.y / cell)) * nc + min(nc - 1, Int(p.t / cell))].append(p.d) }

        // Cellánként a legsűrűbb 2 cm-es ablak mediánja.
        var off = [Double](repeating: .nan, count: nc * nr)
        for k in bins.indices where bins[k].count >= 2 {
            let v = bins[k].sorted()
            var lo = 0, best = (n: 0, lo: 0)
            for hi in v.indices {
                while v[hi] - v[lo] > 0.022 { lo += 1 }
                if hi - lo + 1 > best.n { best = (hi - lo + 1, lo) }
            }
            if best.n >= 2, Double(best.n) >= 0.45 * Double(v.count) { off[k] = v[best.lo + best.n / 2] }
        }

        // A fal tényleges síkja: d = d0 + slope·t.
        var near: [(t: Double, d: Double)] = []
        for k in off.indices where abs(off[k]) < 0.035 { near.append(((Double(k % nc) + 0.5) * cell, off[k])) }
        guard near.count >= 6 else { return [] }
        var d0 = median(near.map(\.d)) ?? 0, slope = 0.0
        for _ in 0..<4 {
            let inl = near.filter { abs($0.d - d0 - slope * $0.t) < 0.018 }
            guard inl.count >= 6 else { break }
            let k = Double(inl.count)
            let mt = inl.reduce(0) { $0 + $1.t } / k, md = inl.reduce(0) { $0 + $1.d } / k
            let stt = inl.reduce(0) { $0 + ($1.t - mt) * ($1.t - mt) }
            slope = L >= 1 && stt > 0.5 ? max(-0.03, min(0.03, inl.reduce(0) { $0 + ($1.t - mt) * ($1.d - md) } / stt)) : 0
            d0 = md - slope * mt
        }
        for k in pts.indices { pts[k].d -= d0 + slope * pts[k].t }
        for k in off.indices where !off[k].isNaN { off[k] -= d0 + slope * (Double(k % nc) + 0.5) * cell }

        // Összefüggő, hasonló mélységű foltok.
        var seen = [Bool](repeating: false, count: nc * nr)
        var regions: [Region] = []
        for start in off.indices where !seen[start] && abs(off[start]) >= minDepth {
            seen[start] = true
            var stack = [start], sum = 0.0, count = 0
            var box = Rect(c0: nc, c1: 0, r0: nr, r1: 0)
            while let k = stack.popLast() {
                let col = k % nc, row = k / nc
                sum += off[k]; count += 1
                box = Rect(c0: min(box.c0, col), c1: max(box.c1, col), r0: min(box.r0, row), r1: max(box.r1, row))
                let mean = sum / Double(count)
                for (dc, dr) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let x = col + dc, y = row + dr
                    guard x >= 0, x < nc, y >= 0, y < nr else { continue }
                    let j = y * nc + x
                    guard !seen[j], abs(off[j]) >= minDepth, abs(off[j] - mean) < 0.03 else { continue }
                    seen[j] = true; stack.append(j)
                }
            }
            if count >= 3 { regions.append(Region(box: box, depth: sum / Double(count), cells: count)) }
        }
        merge(&regions, off: off, nc: nc)
        return regions.compactMap { evaluate($0, pts: pts, off: off, nc: nc, nr: nr, L: L, H: H) }
    }

    /// Az adathiány miatt szétesett foltok összevonása (ha közöttük nem látszik a fal).
    static func merge(_ regions: inout [Region], off: [Double], nc: Int) {
        var changed = true
        while changed {
            changed = false
            outer: for i in regions.indices {
                for j in regions.indices where j > i {
                    let a = regions[i], b = regions[j]
                    guard abs(a.depth - b.depth) < 0.03 else { continue }
                    let tOverlap = min(a.box.c1, b.box.c1) - max(a.box.c0, b.box.c0) + 1
                    let yOverlap = min(a.box.r1, b.box.r1) - max(a.box.r0, b.box.r0) + 1
                    // A két folt közti rés.
                    let gap: Rect
                    if tOverlap > 0 {
                        gap = Rect(c0: max(a.box.c0, b.box.c0), c1: min(a.box.c1, b.box.c1),
                                   r0: min(a.box.r1, b.box.r1) + 1, r1: max(a.box.r0, b.box.r0) - 1)
                    } else if yOverlap > 0, tOverlap >= -1 {
                        gap = Rect(c0: min(a.box.c1, b.box.c1) + 1, c1: max(a.box.c0, b.box.c0) - 1,
                                   r0: max(a.box.r0, b.box.r0), r1: min(a.box.r1, b.box.r1))
                    } else { continue }
                    var wall = 0, total = 0
                    if gap.r0 <= gap.r1, gap.c0 <= gap.c1 {
                        for r in gap.r0...gap.r1 { for c in gap.c0...gap.c1 { total += 1; if abs(off[r * nc + c]) < 0.03 { wall += 1 } } }
                    }
                    guard wall * 5 <= total else { continue }
                    let n = a.cells + b.cells
                    regions[i] = Region(box: Rect(c0: min(a.box.c0, b.box.c0), c1: max(a.box.c1, b.box.c1),
                                                  r0: min(a.box.r0, b.box.r0), r1: max(a.box.r1, b.box.r1)),
                                        depth: (a.depth * Double(a.cells) + b.depth * Double(b.cells)) / Double(n), cells: n)
                    regions.remove(at: j)
                    changed = true
                    break outer
                }
            }
        }
    }

    static func evaluate(_ g: Region, pts: [P], off: [Double], nc: Int, nr: Int, L: Double, H: Double) -> Found? {
        let box = g.box
        let outward = g.depth > 0
        var t0 = Double(box.c0) * cell, t1 = min(L, Double(box.c1 + 1) * cell)
        var y0 = Double(box.r0) * cell, y1 = min(H, Double(box.r1 + 1) * cell)
        // Keskeny pillérnél az oldallapok miatt csak egy oszlop egyértelmű: a szélességet a pontosítás után ellenőrizzük.
        guard t1 - t0 >= minWidth || y1 - y0 >= 0.3, y1 - y0 >= minNicheHeight else { return nil }

        func wallShare(_ cols: ClosedRange<Int>, _ rows: ClosedRange<Int>) -> (wall: Int, data: Int, all: Int) {
            var w = 0, d = 0, a = 0
            for r in rows where r >= 0 && r < nr {
                for c in cols where c >= 0 && c < nc {
                    a += 1
                    let v = off[r * nc + c]
                    if !v.isNaN { d += 1; if abs(v) < 0.03 { w += 1 } }
                }
            }
            return (w, d, a)
        }
        // A felső 30 cm-ben vagy a folt, vagy semmi; alatta nem látszik a fal.
        let top = y1 >= H - 0.2
        let below = box.r0 > 2 ? wallShare(box.c0...box.c1, 2...(box.r0 - 1)) : (wall: 0, data: 0, all: 0)
        let bottom = y0 <= 0.3 || below.wall * 4 < below.all && y0 <= 1.2
        let full = top && bottom
        if !outward, !full { return nil }

        // Élek a nyers pontokból.
        let D = g.depth
        let inY = { (p: P) in p.y > y0 + 0.03 && p.y < y1 - 0.03 }
        let band = pts.filter { $0.t > t0 - 0.12 && $0.t < t1 + 0.12 && inY($0) }
        t0 = edge(band.map { ($0.t, $0.d) }, at: t0, depth: D, inside: 1)
        t1 = edge(band.map { ($0.t, $0.d) }, at: t1, depth: D, inside: -1)
        if t0 < 0.06 { t0 = 0 }
        if t1 > L - 0.06 { t1 = L }
        // Az 5 cm-es rács és a zaj miatt egy kis ráhagyás.
        guard t1 - t0 >= minWidth - 0.005 else { return nil }
        if full { y0 = 0; y1 = H } else {
            let column = pts.filter { $0.t > t0 + 0.02 && $0.t < t1 - 0.02 && $0.y > y0 - 0.12 && $0.y < y1 + 0.12 }.map { ($0.y, $0.d) }
            y0 = y0 <= 0.15 ? 0 : edge(column, at: y0, depth: D, inside: 1)
            y1 = y1 >= H - 0.08 ? H : edge(column, at: y1, depth: D, inside: -1)
            guard y1 - y0 >= minNicheHeight else { return nil }
        }

        // Mélység és laposság a belső pontokból.
        let mt = min(0.025, (t1 - t0) * 0.2)
        let inner = pts.filter { $0.t > t0 + mt && $0.t < t1 - mt && $0.y > y0 + 0.03 && $0.y < y1 - 0.03 }
        let face = inner.filter { abs($0.d - D) < 0.025 }.map(\.d)
        guard face.count >= 12, let depth = median(face), abs(depth) >= minDepth, abs(depth) <= reach else { return nil }
        let inliers = face.filter { abs($0 - depth) < 0.018 }
        let rms = (inliers.reduce(0) { $0 + ($1 - depth) * ($1 - depth) } / Double(max(1, inliers.count))).squareRoot()
        guard Double(inliers.count) >= 0.72 * Double(inner.count), rms < 0.0095 else { return nil }

        // Sík, összefüggő felület: a befoglaló téglalap nagy részén van adat.
        let cov = wallShare(box.c0...box.c1, box.r0...box.r1)
        let filled = Double(g.cells) / Double(max(1, cov.all))
        guard filled >= 0.35, Double(g.cells) >= 0.55 * Double(cov.data) else { return nil }

        // Lefedettség a pontosított téglalapon.
        let tc = max(1, Int((t1 - t0) / cell)), rc = max(1, Int((y1 - y0) / cell))
        var covered = Set<Int>()
        for p in pts where p.t >= t0 && p.t < t1 && p.y >= y0 && p.y < y1 && abs(p.d - depth) < 0.025 {
            covered.insert(min(rc - 1, Int((p.y - y0) / (y1 - y0) * Double(rc))) * tc + min(tc - 1, Int((p.t - t0) / (t1 - t0) * Double(tc))))
        }
        let coverage = Double(covered.count) / Double(tc * rc)

        // Kifelé ugrásnál körben látszania kell a falnak (tükör és átlátás kiszűrése).
        if outward {
            var w = 0, d = 0, a = 0
            var sides = [wallShare((box.c0 - 3)...(box.c0 - 2), box.r0...box.r1), wallShare((box.c1 + 2)...(box.c1 + 3), box.r0...box.r1)]
            if !full {
                if y0 > 0.2 { sides.append(wallShare(box.c0...box.c1, (box.r0 - 3)...(box.r0 - 2))) }
                if y1 < H - 0.2 { sides.append(wallShare(box.c0...box.c1, (box.r1 + 2)...(box.r1 + 3))) }
            }
            for s in sides { w += s.wall; d += s.data; a += s.all }
            // Teljes szélességű visszaugrásnak nincs környezete: az maga a fal.
            guard a > 0, Double(d) >= 0.4 * Double(a), Double(w) >= 0.6 * Double(d) else { return nil }
        }

        // Az oldallapok köztes mélységű pontjai megerősítik a részletet.
        let sideFaces = pts.lazy.filter {
            (abs($0.t - t0) < 0.02 && t0 > 0 || abs($0.t - t1) < 0.02 && t1 < L) && $0.y > y0 && $0.y < y1
                && $0.d / depth > 0.25 && $0.d / depth < 0.75
        }.count >= 8
        let kind: DetailSuggestion.Kind = !outward ? .projection : (full ? .recess : .niche)
        var conf = 0.35 + 0.35 * min(1, coverage / 0.85) + (rms < 0.0085 ? 0.2 : 0.08) + (sideFaces ? 0.1 : 0)
        if kind == .niche, depth > 0.35, !sideFaces { conf *= 0.6 }
        if kind == .projection, !(y1 >= H - 0.01 && box.r1 >= nr - 3 && abs(depth) <= 0.4 && coverage > 0.6) { conf = min(conf, 0.6) }
        return Found(kind: kind, t0: t0, t1: t1, depth: abs(depth), sill: y0, height: y1 - y0, confidence: min(1, conf))
    }

    /// A folt egyik széle a nyers pontokból. `v`: (helyzet, eltolás); `inside` = +1, ha a folt a szélnél nagyobb helyzeteknél van.
    static func edge(_ v: [(x: Double, d: Double)], at guess: Double, depth: Double, inside: Double) -> Double {
        let near = v.filter { abs($0.x - guess) < 0.09 }
        // Az oldallap pontjai pontosan a szélen vannak.
        let side = near.filter { $0.d / depth > 0.25 && $0.d / depth < 0.75 }.map(\.x)
        if side.count >= 8, let m = median(side) { return m }
        // Egyébként a felület és a fal pontjait legjobban szétválasztó határ.
        var marks: [(x: Double, s: Int)] = []
        for p in near {
            if abs(p.d - depth) < 0.02 { marks.append((p.x * inside, -1)) } else if abs(p.d) < 0.02 { marks.append((p.x * inside, 1)) }
        }
        marks.sort { $0.x < $1.x }
        let faces = marks.filter { $0.s < 0 }
        guard !faces.isEmpty else { return guess }
        // Fal nélkül (takarásban) a felület legszélső pontjai döntenek.
        guard faces.count < marks.count else { return faces[faces.count / 50].x * inside - inside * 0.004 }
        var score = 0, best = 0, first = 0, last = 0
        for (i, m) in marks.enumerated() {
            score += m.s
            if score > best { best = score; first = i; last = i } else if score == best { last = i }
        }
        let at = { (i: Int) in best == 0 && i == 0 ? marks[0].x : (marks[i].x + marks[min(i + 1, marks.count - 1)].x) / 2 }
        return (at(first) + at(last)) / 2 * inside
    }

    static func overlapsFurniture(_ f: [Furniture], a: Vec2, u: Vec2, normal: Vec2, width: Double, depth: Double) -> Bool {
        let samples = [0.15, 0.5, 0.85].flatMap { s in [0.6, 1.0].map { a + u * (width * s) - normal * (depth * $0) } }
        return f.contains { item in
            samples.contains { p in
                let q = Rigid2(angle: -item.angle).rotate(p - item.center)
                return abs(q.x) < item.size.x / 2 + 0.04 && abs(q.y) < item.size.y / 2 + 0.04
            }
        }
    }

    /// Sarokpillért mindkét fal megtalál: az egymást fedő alaprajzi téglalapok közül a biztosabb, majd szélesebb marad.
    static func deduplicated(_ list: [DetailSuggestion]) -> [DetailSuggestion] {
        func box(_ s: DetailSuggestion) -> Bounds2 {
            let u = normalized(s.b - s.a), n = Vec2(u.y, -u.x) * (s.kind == .projection ? -s.depth : s.depth)
            return Bounds2([s.a, s.b, s.a + n, s.b + n])
        }
        var kept: [DetailSuggestion] = []
        for s in list.sorted(by: { ($0.confidence, $0.width) > ($1.confidence, $1.width) }) {
            let b = box(s)
            let duplicate = kept.contains { k in
                let o = box(k)
                let w = min(o.max.x, b.max.x) - max(o.min.x, b.min.x), h = min(o.max.y, b.max.y) - max(o.min.y, b.min.y)
                let overlap = min(s.sill + s.height, k.sill + k.height) - max(s.sill, k.sill)
                return w > 0 && h > 0 && overlap > 0 && w * h > 0.4 * min(b.size.x * b.size.y, o.size.x * o.size.y)
            }
            if !duplicate { kept.append(s) }
        }
        return kept
    }
}
