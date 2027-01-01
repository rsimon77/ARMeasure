import Foundation

public struct WeightedPoint: Sendable {
    public var position: Vec3, weight: Double
    public init(_ position: Vec3, weight: Double = 1) { self.position = position; self.weight = weight }
}

/// Nagy megbízhatóságú LiDAR-pontok gyűjtése 2 cm-es rácsba; cellánként az átlag marad meg.
public struct PointCloud: Sendable {
    private struct Key: Hashable { var x: Int32, y: Int32, z: Int32 }
    private struct Cell { var sum: Vec3, n: Int }
    private var cells: [Key: Cell] = [:]
    /// Vízszintes felületek magasság-hisztogramja (2 mm), a belmagassághoz.
    private var up: [Int: Int] = [:], down: [Int: Int] = [:]
    public private(set) var sampleCount = 0
    let voxel = 0.02
    public init() {}

    /// `normal` a kamera felé néző felületi normális.
    public mutating func add(_ p: Vec3, normal: Vec3) {
        guard p.x.isFinite, p.y.isFinite, p.z.isFinite, abs(p.x) < 1e4, abs(p.y) < 1e4, abs(p.z) < 1e4 else { return }
        if normal.y > 0.95 { up[Int((p.y / 0.002).rounded()), default: 0] += 1 }
        else if normal.y < -0.95 { down[Int((p.y / 0.002).rounded()), default: 0] += 1 }
        guard abs(normal.y) < 0.3 else { return }
        let k = Key(x: Int32((p.x / voxel).rounded(.down)), y: Int32((p.y / voxel).rounded(.down)), z: Int32((p.z / voxel).rounded(.down)))
        cells[k, default: Cell(sum: .zero, n: 0)].sum += p
        cells[k]!.n += 1
        sampleCount += 1
    }
    /// Az egyetlen mérésből származó (zajgyanús) cellákat kihagyja; a súly korlátos, hogy a sokáig nézett rész ne nyomja el a többit.
    public var wallPoints: [WeightedPoint] {
        cells.values.compactMap { $0.n < 2 ? nil : WeightedPoint($0.sum / Double($0.n), weight: Double(min($0.n, 20))) }
    }
    public func refinedFloor(near y: Double) -> Double? { Self.peak(up, near: y) }
    public func refinedCeiling(near y: Double) -> Double? { Self.peak(down, near: y) }

    static func peak(_ h: [Int: Int], near y: Double) -> Double? {
        let c = Int((y / 0.002).rounded())
        let window = { (k: Int, r: Int) in (k - r...k + r).reduce(0) { $0 + (h[$1] ?? 0) } }
        guard let best = (c - 50...c + 50).max(by: { window($0, 4) < window($1, 4) }) else { return nil }
        let bins = best - 8...best + 8
        let n = bins.reduce(0) { $0 + (h[$1] ?? 0) }
        guard n >= 300 else { return nil }
        return bins.reduce(0.0) { $0 + Double(h[$1] ?? 0) * Double($1) } / Double(n) * 0.002
    }
}
