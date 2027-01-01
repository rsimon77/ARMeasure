import FloorPlanKit
import SwiftUI

/// A telefonos és a Mac kontúrszerkesztő közös részei.

/// Térkoordináta ↔ képernyő: a főfalak tengelyirányba forgatva, nagyítva.
struct ContourProjection {
    var turn: Rigid2
    /// A nézet közepére eső (már elforgatott) pont.
    var center: Vec2
    var scale: Double
    var mid: CGPoint

    /// `bounds` (elforgatott koordinátákban) `padding` ráhagyással töltse ki a nézetet.
    init(turn: Rigid2, bounds: Bounds2, size: CGSize, padding: Double = 44, zoom: Double, pan: CGSize) {
        let fit = max(1, min((size.width - 2 * padding) / max(bounds.size.x, 0.1), (size.height - 2 * padding) / max(bounds.size.y, 0.1)))
        self.turn = turn; center = bounds.center; scale = fit * zoom
        mid = CGPoint(x: size.width / 2 + pan.width, y: size.height / 2 + pan.height)
    }

    func view(_ q: Vec2) -> CGPoint { CGPoint(x: mid.x + (q.x - center.x) * scale, y: mid.y + (q.y - center.y) * scale) }
    func point(_ p: Vec2) -> CGPoint { view(turn.apply(p)) }
    func turned(_ p: CGPoint) -> Vec2 { center + Vec2(p.x - mid.x, p.y - mid.y) / scale }
    func unturn(_ q: Vec2) -> Vec2 { Rigid2(angle: -turn.angle).rotate(q) }
    func plan(_ p: CGPoint) -> Vec2 { unturn(turned(p)) }

    /// Nagyítás úgy, hogy a `p` pont alatti hely ne mozduljon.
    static func pan(_ pan: CGSize, zoomedBy k: Double, around p: CGPoint, in size: CGSize) -> CGSize {
        let a = CGSize(width: p.x - size.width / 2, height: p.y - size.height / 2)
        return CGSize(width: a.width - (a.width - pan.width) * k, height: a.height - (a.height - pan.height) * k)
    }

    // MARK: Találatvizsgálat

    /// A legközelebbi sarok `radius` ponton belül; rövid falaknál a közelebbi nyer.
    func corner(at p: CGPoint, in room: Room, radius: Double) -> Int? {
        let d = room.corners.map { c in let q = point(c); return hypot(q.x - p.x, q.y - p.y) }
        return d.indices.min { d[$0] < d[$1] }.flatMap { d[$0] <= radius ? $0 : nil }
    }

    /// A legközelebbi fal és a rajta lévő hely méterben.
    func wall(at p: CGPoint, in room: Room, radius: Double) -> (i: Int, t: Double)? {
        let q = plan(p), c = room.corners, n = c.count
        let d = (0..<n).map { Polygon.distance(q, toSegment: c[$0], c[($0 + 1) % n]) }
        guard let i = d.indices.min(by: { d[$0] < d[$1] }), d[i] * scale <= radius else { return nil }
        return (i, max(0, min(room.wallLength(i), dot(q - c[i], normalized(c[(i + 1) % n] - c[i])))))
    }

    /// Javaslat a pontban; keskeny részletnél is eltalálható.
    func suggestion(at p: CGPoint, in room: Room, radius: Double) -> DetailSuggestion? {
        let q = plan(p)
        return (room.suggestions ?? []).first { s in
            let o = room.outline(of: s)
            guard o.count == 4 else { return false }
            return Polygon.contains(o, q) || Polygon.distance(q, toSegment: (o[0] + o[1]) / 2, (o[2] + o[3]) / 2) * scale < radius
        }
    }
}

/// A LiDAR-pontok előre kirajzolt képe, hogy a húzás sok pontnál is folyamatos maradjon.
struct ContourUnderlay: @unchecked Sendable {
    static let low = SIMD3(0.92, 0.45, 0.05), high = SIMD3(0.05, 0.55, 0.68)
    let image: CGImage
    /// Az elforgatott koordinátákban lefedett terület.
    let bounds: Bounds2

    init?(_ points: ScanPoints, around corners: [Vec2], turn: Rigid2, showLow: Bool = true, showHigh: Bool = true) {
        var area = Bounds2(corners.map(turn.apply))
        guard !area.isEmpty else { return nil }
        area.add(area.min - Vec2(1, 1)); area.add(area.max + Vec2(1, 1))
        let pixel = max(0.01, max(area.size.x, area.size.y) / 1600)
        let w = Int(area.size.x / pixel) + 2, h = Int(area.size.y / pixel) + 2
        var counts = [[UInt16]](repeating: [UInt16](repeating: 0, count: w * h), count: 2)
        for (band, range) in [(0.3, 1.2), (1.2, 2.0)].enumerated() where band == 0 ? showLow : showHigh {
            for p in points.section(from: range.0, to: range.1) {
                let q = (turn.apply(p) - area.min) / pixel
                guard q.x >= 0, q.y >= 0, q.x < Double(w - 1), q.y < Double(h - 1) else { continue }
                let i = Int(q.y) * w + Int(q.x)
                for j in [i, i + 1, i + w, i + w + 1] where counts[band][j] < 100 { counts[band][j] += 1 }
            }
        }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) {
            let a = Double(counts[0][i]), b = Double(counts[1][i])
            guard a + b > 0 else { continue }
            let color = (Self.low * a + Self.high * b) / (a + b), alpha = min(0.9, 0.3 + (a + b) * 0.08)
            for k in 0..<3 { pixels[4 * i + k] = UInt8(color[k] * alpha * 255) }
            pixels[4 * i + 3] = UInt8(alpha * 255)
        }
        let image = pixels.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
        guard let image else { return nil }
        self.image = image
        var covered = Bounds2()
        covered.add(area.min); covered.add(area.min + Vec2(Double(w), Double(h)) * pixel)
        bounds = covered
    }

    func draw(in context: GraphicsContext, _ pr: ContourProjection) {
        let a = pr.view(bounds.min), b = pr.view(bounds.max)
        context.draw(Image(decorative: image, scale: 1).interpolation(.none), in: CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y))
    }
}

/// A különbség előjellel és színnel.
private func differenceColor(_ d: Double) -> Color { abs(d) < 0.0005 ? .secondary : d > 0 ? .blue : .red }

struct WallChangeRow: View {
    let change: WallChange
    let fine: Bool
    var body: some View {
        HStack(spacing: 6) {
            Text(change.values(fine: fine))
            if let old = change.old, let new = change.new {
                Text("(\(WallChange.difference(new - old, fine: fine)))").bold().foregroundStyle(differenceColor(new - old))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(change.text(fine: fine))
    }
}

struct AreaChangeRow: View {
    let old: Double, new: Double
    var body: some View {
        HStack(spacing: 6) {
            Text("Terület: \(Format.area(old)) → \(Format.area(new))")
            Text("(\(WallChange.areaDifference(new - old)))").bold().foregroundStyle(differenceColor(abs(new - old) < 0.005 ? 0 : new - old))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(WallChange.areaText(old, new))
    }
}
