import Foundation

public struct Plane: Sendable, Equatable {
    public var center: Vec3, normal: Vec3, rms: Double, count: Int
}

public enum PlaneFit {
    /// Robusztus síkillesztés (főkomponens + Tukey-súlyozás).
    public static func fit(_ pts: [Vec3], cutoff: Double = 0.02) -> Plane? {
        guard pts.count >= 20 else { return nil }
        let c0 = Vec3(median(pts.map(\.x))!, median(pts.map(\.y))!, median(pts.map(\.z))!)
        var weights = pts.map { length($0 - c0) < 1 ? 1.0 : 0 }
        var center = c0, normal = Vec3(0, 0, 1)
        for i in 0..<15 {
            let sw = weights.reduce(0, +)
            guard sw > 0 else { return nil }
            center = zip(pts, weights).reduce(Vec3.zero) { $0 + $1.0 * $1.1 } / sw
            var m = [[Double]](repeating: [0, 0, 0], count: 3)
            for (p, w) in zip(pts, weights) where w > 0 {
                let d = p - center
                for r in 0..<3 { for k in 0..<3 { m[r][k] += w * d[r] * d[k] } }
            }
            normal = smallestEigenvector(m)
            // Eleinte tágabb küszöb, hogy a ferde kezdősík is ráálljon a falra.
            let cut = max(cutoff, 0.08 / Double(i + 1))
            weights = pts.map { let r = dot($0 - center, normal) / cut; return abs(r) < 1 ? (1 - r * r) * (1 - r * r) : 0 }
        }
        let r = pts.map { dot($0 - center, normal) }.filter { abs($0) < cutoff }
        guard r.count >= pts.count / 2 else { return nil }
        return Plane(center: center, normal: normal, rms: (r.reduce(0) { $0 + $1 * $1 } / Double(r.count)).squareRoot(), count: r.count)
    }

    /// Két közel párhuzamos sík távolsága; nil, ha a szögeltérés túl nagy.
    public static func distance(_ a: Plane, _ b: Plane, maxAngle: Double = 6 * .pi / 180) -> Double? {
        let nb = dot(a.normal, b.normal) < 0 ? -b.normal : b.normal
        guard abs(dot(a.normal, nb)) > cos(maxAngle) else { return nil }
        return abs(dot(b.center - a.center, normalized(a.normal + nb)))
    }

    /// Szimmetrikus 3×3 mátrix legkisebb sajátértékéhez tartozó vektor (Jacobi).
    static func smallestEigenvector(_ input: [[Double]]) -> Vec3 {
        var a = input
        var v: [[Double]] = [[1, 0, 0], [0, 1, 0], [0, 0, 1]]
        for _ in 0..<30 {
            for (p, q) in [(0, 1), (0, 2), (1, 2)] where abs(a[p][q]) > 1e-15 {
                let th = (a[q][q] - a[p][p]) / (2 * a[p][q])
                let t = (th >= 0 ? 1.0 : -1.0) / (abs(th) + (th * th + 1).squareRoot())
                let c = 1 / (t * t + 1).squareRoot(), s = t * c
                for k in 0..<3 { let x = a[k][p], y = a[k][q]; a[k][p] = c * x - s * y; a[k][q] = s * x + c * y }
                for k in 0..<3 { let x = a[p][k], y = a[q][k]; a[p][k] = c * x - s * y; a[q][k] = s * x + c * y }
                for k in 0..<3 { let x = v[k][p], y = v[k][q]; v[k][p] = c * x - s * y; v[k][q] = s * x + c * y }
            }
        }
        let i = (0..<3).min { a[$0][$0] < a[$1][$1] }!
        return normalized(Vec3(v[0][i], v[1][i], v[2][i]))
    }
}
