import Foundation

public enum CSVExport {
    /// Magyar Excelhez: pontosvessző, tizedesvessző, UTF-8 BOM.
    public static func files(_ project: Project, thickness: Double) -> [(name: String, content: String)] {
        var rooms = [["Szint", "Szoba", "Alapterület (m²)", "Kerület (m)", "Belmagasság (m)", "Belmagasság forrása", "Nettó falfelület (m²)"]]
        var walls = [["Szint", "Szoba", "Fal", "Hossz (m)", "Szkennelt hossz (m)", "Hossz forrása", "Falvastagság (m)", "Vastagság mért", "LiDAR-pontok", "Szórás (mm)", "Minőség"]]
        var opens = [["Szint", "Szoba", "Fal", "Típus", "Szélesség (m)", "Magasság (m)", "Parapet (m)", "Távolság a fal elejétől (m)", "Mélység (m)"]]
        var meas = [["Szint", "Szoba", "Cél", "Mért (m)", "Eszköz", "Eltérés a szkenneléstől (mm)", "Maradék hiba (mm)", "Gyanús"]]
        for level in project.levels {
            for r in LevelLayout(rooms: level.rooms, defaultThickness: thickness).rooms {
                let room = r.room, head = [level.name, room.name]
                let solid = r.edges.filter { !$0.isVirtual }.reduce(0) { $0 + $1.length } * room.height
                let holes = room.openings.filter { $0.kind != .niche }.reduce(0) { $0 + $1.width * $1.height }
                rooms.append(head + [n(room.area), n(room.perimeter), n(room.height), room.heightSource.title, n(max(0, solid - holes))])
                for (i, e) in r.edges.enumerated() {
                    let q = room.walls[i].quality
                    walls.append(head + ["\(i + 1)", n(e.length), n(room.scannedWallLength(i)), e.isMeasured ? "Mért" : e.isVirtual ? "Nem látott" : "Szkennelt",
                                         e.isVirtual ? "" : n(e.thickness), e.isVirtual ? "" : e.thicknessMeasured ? "igen" : "nem",
                                         q.map { "\($0.points)" } ?? "", q.map { n($0.rms * 1000, 1) } ?? "", q?.grade.title ?? ""])
                }
                for o in room.openings {
                    guard let i = room.wallIndex(o.wallID) else { continue }
                    opens.append(head + ["\(i + 1)", o.kind.title, n(o.width), n(o.height), n(o.sill), n(max(0, o.position * room.wallLength(i) - o.width / 2)),
                                         o.kind == .niche ? o.depth.map { n($0) } ?? "" : ""])
                }
                var copy = room
                for c in Adjustment.apply(to: &copy) {
                    guard let m = room.measurements.first(where: { $0.id == c.id }) else { continue }
                    meas.append(head + [room.title(of: m.target), n(m.value), m.source.title, n(c.deviation * 1000, 0), n(c.residual * 1000, 1), c.isSuspicious ? "igen" : "nem"])
                }
            }
        }
        return [("szobak.csv", rooms), ("falak.csv", walls), ("nyilaszarok.csv", opens), ("meresek.csv", meas)].map { name, rows in
            (name, "\u{FEFF}" + rows.map { $0.map(escape).joined(separator: ";") }.joined(separator: "\r\n") + "\r\n")
        }
    }
    static func n(_ v: Double, _ d: Int = 3) -> String { Format.number(v, d) }
    static func escape(_ s: String) -> String {
        s.contains(where: { ";\"\n\r".contains($0) }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
    }
}

extension WallQuality.Grade {
    public var title: String { switch self { case .good: "Jó"; case .medium: "Közepes"; case .weak: "Gyenge" } }
}
extension Opening.Kind {
    public var title: String { switch self { case .door: "Ajtó"; case .window: "Ablak"; case .opening: "Átjáró"; case .niche: "Falfülke" } }
}
extension Room {
    public func title(of t: Measurement.Target) -> String {
        switch t {
        case .wall(let id): wallIndex(id).map { "\($0 + 1). fal" } ?? "Törölt fal"
        case .diagonal(let i, let j): "\(i + 1)–\(j + 1). sarok átlója"
        }
    }
}

/// AutoCAD R12 ASCII DXF, méterben, felfelé növő y-tengellyel.
public enum DXFExport {
    public static func make(_ level: Level, thickness: Double) -> String {
        var s = ""
        func g(_ c: Int, _ v: String) { s += "\(c)\r\n\(v)\r\n" }
        func f(_ v: Double) -> String { String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), v) }
        func pt(_ p: Vec2, _ k: Int = 0) { g(10 + k, f(p.x)); g(20 + k, f(-p.y)); g(30 + k, "0.0") }
        func line(_ l: String, _ a: Vec2, _ b: Vec2) { g(0, "LINE"); g(8, l); pt(a); pt(b, 1) }
        func poly(_ l: String, _ p: [Vec2]) {
            g(0, "POLYLINE"); g(8, l); g(66, "1"); pt(.zero); g(70, "1")
            for q in p { g(0, "VERTEX"); g(8, l); pt(q) }
            g(0, "SEQEND"); g(8, l)
        }
        func text(_ l: String, _ p: Vec2, _ h: Double, _ t: String, _ deg: Double = 0) {
            g(0, "TEXT"); g(8, l); pt(p); g(40, f(h)); g(1, escape(t)); g(50, f(deg)); g(72, "1"); pt(p, 1)
        }
        g(0, "SECTION"); g(2, "HEADER"); g(9, "$ACADVER"); g(1, "AC1009"); g(9, "$INSUNITS"); g(70, "6"); g(0, "ENDSEC")
        g(0, "SECTION"); g(2, "TABLES")
        let layers = [("BELSO_KONTUR", 7), ("FALAK", 8), ("AJTOK", 3), ("ABLAKOK", 5), ("ATJAROK", 4), ("FULKEK", 6), ("BUTOROK", 9), ("MERETEK", 1), ("FELIRATOK", 2)]
        g(0, "TABLE"); g(2, "LAYER"); g(70, "\(layers.count)")
        for (n, c) in layers { g(0, "LAYER"); g(2, n); g(70, "0"); g(62, "\(c)"); g(6, "CONTINUOUS") }
        g(0, "ENDTAB"); g(0, "ENDSEC"); g(0, "SECTION"); g(2, "ENTITIES")
        for r in LevelLayout(rooms: level.rooms, defaultThickness: thickness).rooms {
            poly("BELSO_KONTUR", r.corners)
            for e in r.edges {
                if !e.isVirtual { poly("FALAK", e.quad) }
                var a = -atan2(e.dir.y, e.dir.x) * 180 / .pi
                if a > 90.5 { a -= 180 } else if a <= -89.5 { a += 180 }
                text("MERETEK", (e.a + e.b) / 2 - e.out * 0.12, 0.08, Format.number(e.length, 3), a)
            }
            for p in r.partitions { line("FALAK", p.0, p.1) }
            for o in r.openings {
                let t = o.out * (o.opening.kind == .niche ? o.nicheDepth : o.thickness)
                let layer = switch o.opening.kind { case .door: "AJTOK"; case .window: "ABLAKOK"; case .opening: "ATJAROK"; case .niche: "FULKEK" }
                poly(layer, [o.a, o.b, o.b + t, o.a + t])
            }
            for x in r.furniture { poly("BUTOROK", x.outline); text("BUTOROK", (x.outline[0] + x.outline[2]) / 2, 0.08, x.name) }
            text("FELIRATOK", r.label, 0.16, r.room.name)
            text("FELIRATOK", r.label + Vec2(0, 0.24), 0.12, Format.number(r.room.area, 2) + " m2")
        }
        g(0, "ENDSEC"); g(0, "EOF")
        return s
    }
    /// Az R12 nem ismeri az UTF-8-at, ezért az ékezetek \U+XXXX alakban kerülnek a fájlba.
    static func escape(_ s: String) -> String {
        s.utf16.map { $0 < 32 ? " " : $0 < 127 ? String(UnicodeScalar(UInt8($0))) : String(format: "\\U+%04X", $0) }.joined()
    }
}
