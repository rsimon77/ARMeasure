import Foundation

/// A falakat a nyers LiDAR-pontokhoz illeszti: falanként robusztus egyenes, a sarkok az egyenesek metszéspontjai.
public enum WallRefiner {
    static let maxShift = 0.06, maxSlope = tan(3 * Double.pi / 180), maxCornerMove = 0.12

    public static func refine(_ room: Room, points: [WeightedPoint], floorY: Double) -> Room {
        let n = room.corners.count
        var out = room
        var lines: [(p: Vec2, u: Vec2)] = []
        for i in 0..<n {
            let a = room.corners[i], b = room.corners[(i + 1) % n]
            var line = (p: a, u: normalized(b - a))
            if !room.walls[i].isVirtual {
                let fit = fitWall(a, b, room: room, wall: room.walls[i], points: points, floorY: floorY)
                out.walls[i].quality = fit.quality
                if let l = fit.line { line = l }
            }
            lines.append(line)
        }
        let corners = (0..<n).map { i -> Vec2 in
            let prev = (i + n - 1) % n, old = room.corners[i]
            let v0 = room.walls[prev].isVirtual, v1 = room.walls[i].isVirtual
            let project = { (l: (p: Vec2, u: Vec2)) in l.p + l.u * dot(old - l.p, l.u) }
            let new: Vec2
            switch (v0, v1) {
            case (true, true): new = old
            case (true, false): new = project(lines[i])
            case (false, true): new = project(lines[prev])
            case (false, false):
                new = intersect(lines[prev].p, lines[prev].u, lines[i].p, lines[i].u) ?? (project(lines[prev]) + project(lines[i])) / 2
            }
            return length(new - old) <= maxCornerMove ? new : old
        }
        guard !Polygon.selfIntersects(corners), Polygon.signedArea(corners) > 0 else { return out }
        // A nyílászárók a valós helyükön maradjanak akkor is, ha a fal kezdőpontja elmozdult.
        for k in out.openings.indices {
            guard let i = room.wallIndex(out.openings[k].wallID) else { continue }
            let a = room.corners[i], b = room.corners[(i + 1) % n], p = a + (b - a) * out.openings[k].position
            let a2 = corners[i], d2 = corners[(i + 1) % n] - a2
            guard dot(d2, d2) > 1e-6 else { continue }
            out.openings[k].position = min(1, max(0, dot(p - a2, d2) / dot(d2, d2)))
        }
        out.scannedCorners = corners
        out.corners = corners
        return out
    }

    static func fitWall(_ a: Vec2, _ b: Vec2, room: Room, wall: Wall, points: [WeightedPoint], floorY: Double)
        -> (line: (p: Vec2, u: Vec2)?, quality: WallQuality) {
        let L = length(b - a), u = normalized(b - a), out = Vec2(u.y, -u.x)
        let inset = min(0.10, L * 0.2)
        let holes = room.openings.filter { $0.wallID == wall.id }.map {
            (t0: $0.position * L - $0.width / 2 - 0.08, t1: $0.position * L + $0.width / 2 + 0.08,
             y0: $0.sill - 0.08, y1: $0.sill + $0.height + 0.08)
        }
        struct S { var t: Double, d: Double, w: Double }
        var s: [S] = []
        for p in points {
            let q = Vec2(p.position.x, p.position.z) - a
            let d = dot(q, out)
            guard abs(d) < 0.12 else { continue }
            let t = dot(q, u), y = p.position.y - floorY
            // A szegélyléc és a mennyezeti díszléc sávja kimarad.
            guard t > inset, t < L - inset, y > 0.15, y < room.height - 0.12 else { continue }
            if holes.contains(where: { t > $0.t0 && t < $0.t1 && y > $0.y0 && y < $0.y1 }) { continue }
            s.append(S(t: t - L / 2, d: d, w: p.weight))
        }
        let weak = WallQuality(points: s.count, rms: 0, coverage: 0, shift: 0, grade: .weak)
        guard s.count >= 150 else { return (nil, weak) }

        // A fal a legkülső jelentős csúcs: az elé tolt bútor beljebb ad csúcsot.
        let bin = 0.005, half = 24
        var h = [Double](repeating: 0, count: 2 * half + 1)
        for x in s { h[min(2 * half, max(0, Int((x.d / bin).rounded()) + half))] += x.w }
        let sm = h.indices.map { i in (max(0, i - 2)...min(2 * half, i + 2)).reduce(0) { $0 + h[$1] } }
        let top = sm.max() ?? 0
        guard let peak = sm.indices.reversed().first(where: { i in
            sm[i] >= 0.35 * top && (i == 0 || sm[i] >= sm[i - 1]) && (i == 2 * half || sm[i] >= sm[i + 1])
        }) else { return (nil, weak) }

        var alpha = Double(peak - half) * bin, beta = 0.0
        let c = 0.02, tilt = L >= 1
        for _ in 0..<20 {
            var sw = 0.0, st = 0.0, sd = 0.0, stt = 0.0, std = 0.0
            for x in s {
                let r = (x.d - alpha - beta * x.t) / c
                guard abs(r) < 1 else { continue }
                let w = x.w * (1 - r * r) * (1 - r * r)
                sw += w; st += w * x.t; sd += w * x.d; stt += w * x.t * x.t; std += w * x.t * x.d
            }
            guard sw > 0 else { return (nil, weak) }
            let det = sw * stt - st * st
            let nb = tilt && det > 1e-9 ? (sw * std - st * sd) / det : 0
            let na = (sd - nb * st) / sw
            let done = abs(na - alpha) < 1e-6 && abs(nb - beta) < 1e-7
            alpha = na; beta = nb
            if done { break }
        }
        var n = 0, sw = 0.0, sr = 0.0
        var bins = Set<Int>()
        for x in s {
            let r = x.d - alpha - beta * x.t
            guard abs(r) < c else { continue }
            n += 1; sw += x.w; sr += x.w * r * r
            bins.insert(Int((x.t + L / 2) / 0.1))
        }
        let rms = sw > 0 ? (sr / sw).squareRoot() : 0
        let coverage = min(1, Double(bins.count) * 0.1 / max(0.1, L - 2 * inset))
        let ok = n >= 150 && coverage >= 0.35 && abs(alpha) <= maxShift && abs(beta) <= maxSlope
        let grade: WallQuality.Grade = !ok ? .weak : (rms < 0.009 && coverage > 0.6 ? .good : .medium)
        let q = WallQuality(points: n, rms: rms, coverage: coverage, shift: ok ? alpha : 0, grade: grade)
        guard ok else { return (nil, q) }
        return ((p: a + u * (L / 2) + out * alpha, u: normalized(u + out * beta)), q)
    }
}
