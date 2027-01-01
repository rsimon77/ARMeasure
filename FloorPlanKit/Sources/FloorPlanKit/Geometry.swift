import Foundation

/// Alaprajzi pont méterben: x = világ X, y = világ Z. Felülnézetben az y lefelé nő (mint a képernyőn).
public typealias Vec2 = SIMD2<Double>
public typealias Vec3 = SIMD3<Double>

@inlinable public func dot(_ a: Vec2, _ b: Vec2) -> Double { a.x * b.x + a.y * b.y }
@inlinable public func cross(_ a: Vec2, _ b: Vec2) -> Double { a.x * b.y - a.y * b.x }
@inlinable public func length(_ a: Vec2) -> Double { dot(a, a).squareRoot() }
@inlinable public func dot(_ a: Vec3, _ b: Vec3) -> Double { a.x * b.x + a.y * b.y + a.z * b.z }
@inlinable public func length(_ a: Vec3) -> Double { dot(a, a).squareRoot() }
public func normalized(_ a: Vec2) -> Vec2 { let l = length(a); return l > 1e-12 ? a / l : Vec2(1, 0) }
public func normalized(_ a: Vec3) -> Vec3 { let l = length(a); return l > 1e-12 ? a / l : Vec3(1, 0, 0) }

/// Merev mozgatás: forgatás az origó körül, majd eltolás.
public struct Rigid2: Codable, Hashable, Sendable {
    public var angle: Double
    public var offset: Vec2
    public init(angle: Double = 0, offset: Vec2 = .zero) { self.angle = angle; self.offset = offset }
    public func rotate(_ p: Vec2) -> Vec2 {
        let c = cos(angle), s = sin(angle)
        return Vec2(c * p.x - s * p.y, s * p.x + c * p.y)
    }
    public func apply(_ p: Vec2) -> Vec2 { rotate(p) + offset }
    /// Előbb `self`, utána `next`.
    public func then(_ next: Rigid2) -> Rigid2 { Rigid2(angle: angle + next.angle, offset: next.apply(offset)) }
    public static func rotation(_ angle: Double, around c: Vec2) -> Rigid2 {
        let r = Rigid2(angle: angle)
        return Rigid2(angle: angle, offset: c - r.rotate(c))
    }
}

public struct Bounds2: Equatable, Sendable {
    public var min = Vec2(.infinity, .infinity), max = Vec2(-.infinity, -.infinity)
    public init() {}
    public init(_ pts: [Vec2]) { pts.forEach { add($0) } }
    public mutating func add(_ p: Vec2) {
        min = Vec2(Swift.min(min.x, p.x), Swift.min(min.y, p.y)); max = Vec2(Swift.max(max.x, p.x), Swift.max(max.y, p.y))
    }
    public var isEmpty: Bool { min.x > max.x }
    public var size: Vec2 { isEmpty ? .zero : max - min }
    public var center: Vec2 { isEmpty ? .zero : (min + max) / 2 }
}

public enum Polygon {
    public static func signedArea(_ p: [Vec2]) -> Double {
        guard p.count > 2 else { return 0 }
        let o = p[0]
        return p.indices.reduce(0) { $0 + cross(p[$1] - o, p[($1 + 1) % p.count] - o) } / 2
    }
    public static func area(_ p: [Vec2]) -> Double { abs(signedArea(p)) }
    public static func perimeter(_ p: [Vec2]) -> Double {
        p.indices.reduce(0) { $0 + length(p[($1 + 1) % p.count] - p[$1]) }
    }
    public static func contains(_ poly: [Vec2], _ p: Vec2) -> Bool {
        var inside = false
        var j = poly.count - 1
        for i in poly.indices {
            let a = poly[i], b = poly[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }
    public static func distance(_ p: Vec2, toSegment a: Vec2, _ b: Vec2) -> Double {
        let d = b - a, l2 = dot(d, d)
        let t = l2 > 0 ? Swift.max(0, Swift.min(1, dot(p - a, d) / l2)) : 0
        return length(p - (a + d * t))
    }
    public static func selfIntersects(_ p: [Vec2]) -> Bool {
        let n = p.count
        guard n > 3 else { return false }
        for i in 0..<n {
            for j in (i + 1)..<n where j != i && (j + 1) % n != i && (i + 1) % n != j {
                let a = p[i], b = p[(i + 1) % n], c = p[j], d = p[(j + 1) % n]
                if cross(b - a, c - a) * cross(b - a, d - a) < -1e-9, cross(d - c, a - c) * cross(d - c, b - c) < -1e-9 { return true }
            }
        }
        return false
    }
    /// A határoló élektől legtávolabbi belső pont közelítése (feliratnak).
    public static func labelPoint(_ poly: [Vec2]) -> Vec2 {
        let b = Bounds2(poly)
        var best = b.center, bestD = -Double.infinity
        for i in 1..<24 {
            for j in 1..<24 {
                let p = b.min + Vec2(b.size.x * Double(i) / 24, b.size.y * Double(j) / 24)
                guard contains(poly, p) else { continue }
                var d = Double.infinity
                for k in poly.indices { d = Swift.min(d, distance(p, toSegment: poly[k], poly[(k + 1) % poly.count])) }
                d -= 0.02 * length(p - b.center)
                if d > bestD { bestD = d; best = p }
            }
        }
        return best
    }
}

/// Két egyenes metszéspontja (pont + irány); nil, ha közel párhuzamosak.
public func intersect(_ p: Vec2, _ u: Vec2, _ q: Vec2, _ v: Vec2, minSine: Double = 0.26) -> Vec2? {
    let d = cross(normalized(u), normalized(v))
    guard abs(d) > minSine else { return nil }
    return p + normalized(u) * (cross(q - p, normalized(v)) / d)
}
