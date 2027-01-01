import Foundation

/// Egy szoba mentett LiDAR-falpontjai a szoba saját koordinátáiban (kalibrálva); az y a padlótól mért magasság.
public struct ScanPoints: Sendable {
    public var points: [WeightedPoint]
    public init(points: [WeightedPoint]) { self.points = points }
    /// Nyers (világkoordinátás) pontokból.
    public init(raw: [WeightedPoint], floorY: Double, scale: Double) {
        points = raw.map { WeightedPoint(Vec3($0.position.x, $0.position.y - floorY, $0.position.z) * scale, weight: $0.weight) }
    }
    /// Formátum: "FPSP", verzió, pontszám (UInt32), majd pontonként x, y, z, súly (Float32); minden little endian.
    static let magic: [UInt8] = Array("FPSP".utf8), version: UInt32 = 1, header = 12, stride = 16

    public func encoded() -> Data {
        var d = Data(Self.magic)
        d.reserveCapacity(Self.header + points.count * Self.stride)
        func put(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        put(Self.version); put(UInt32(points.count))
        for p in points {
            for v in [p.position.x, p.position.y, p.position.z, p.weight] { put(Float(v).bitPattern) }
        }
        return d
    }
    public init?(data: Data) {
        let b = [UInt8](data)
        guard b.count >= Self.header, Array(b[0..<4]) == Self.magic else { return nil }
        let word = { (o: Int) in b.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: o, as: UInt32.self)) } }
        let n = Int(word(8))
        guard word(4) == Self.version, b.count == Self.header + n * Self.stride else { return nil }
        var out: [WeightedPoint] = []
        out.reserveCapacity(n)
        for i in 0..<n {
            let o = Self.header + i * Self.stride
            let f = { (k: Int) in Double(Float(bitPattern: word(o + 4 * k))) }
            let x = f(0), y = f(1), z = f(2), w = f(3)
            guard x.isFinite, y.isFinite, z.isFinite, w.isFinite, w >= 0 else { return nil }
            out.append(WeightedPoint(Vec3(x, y, z), weight: w))
        }
        points = out
    }
    /// Felülnézeti pontok egy magassági sávból.
    public func section(from y0: Double, to y1: Double) -> [Vec2] {
        points.compactMap { $0.position.y >= y0 && $0.position.y <= y1 ? Vec2($0.position.x, $0.position.z) : nil }
    }
}
