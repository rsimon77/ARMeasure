import CoreGraphics
import CoreText
import Foundation

public enum Format {
    static let locale = Locale(identifier: "hu_HU")
    public static func number(_ v: Double, _ digits: Int) -> String { String(format: "%.\(digits)f", locale: locale, v) }
    public static func meters(_ v: Double) -> String { number(v, 2) + " m" }
    /// Falhossz milliméteres kijelzéssel.
    public static func precise(_ v: Double) -> String { number(v, 3) + " m" }
    public static func area(_ v: Double) -> String { number(v, 2) + " m²" }
    /// Magyar vagy angol tizedesjelű méterérték beolvasása.
    public static func parse(_ s: String) -> Double? {
        let t = s.replacingOccurrences(of: ",", with: ".").filter { !$0.isWhitespace }
        guard let v = Double(t), v.isFinite, v > 0 else { return nil }
        return v
    }
}

/// Lefelé növő y-tengelyű CGContextbe rajzol (képernyő, PDF és PNG közös kódja).
public struct PlanRenderer {
    public struct Options: Sendable {
        public var dimensions = true, furniture = true, labels = true, quality = false
        public var fontSize: CGFloat = 8
        public var selectedWall: UUID?
        public var theme = PlanTheme.classic
        public init() {}
    }
    public var layout: LevelLayout
    public var options: Options
    /// Pont/méter.
    public var scale: CGFloat
    /// A rajz bal felső sarkának helye.
    public var origin: CGPoint
    public init(layout: LevelLayout, options: Options = Options(), scale: CGFloat, origin: CGPoint) {
        self.layout = layout; self.options = options; self.scale = scale; self.origin = origin
    }

    public func point(_ p: Vec2) -> CGPoint {
        CGPoint(x: origin.x + CGFloat(p.x - layout.bounds.min.x) * scale, y: origin.y + CGFloat(p.y - layout.bounds.min.y) * scale)
    }
    public func plan(_ p: CGPoint) -> Vec2 {
        Vec2(Double((p.x - origin.x) / scale), Double((p.y - origin.y) / scale)) + layout.bounds.min
    }

    private var theme: PlanTheme { options.theme }

    public func draw(in ctx: CGContext) {
        guard !layout.bounds.isEmpty else { return }
        ctx.saveGState(); defer { ctx.restoreGState() }
        for r in layout.rooms {
            for e in r.edges where !e.isVirtual { fill(ctx, e.quad, wallColor(e)) }
        }
        for (i, r) in layout.rooms.enumerated() { fill(ctx, r.corners, theme.roomFill(i).cgColor) }
        // A feliratok helye: ide nem kerülhet bútornév.
        var taken: [CGRect] = []
        for r in layout.rooms {
            if options.labels { taken.append(plate(r)) }
            if options.dimensions { taken += r.edges.compactMap { dimension($0)?.box } }
        }
        for r in layout.rooms {
            ctx.setLineWidth(1); ctx.setStrokeColor(theme.secondary.cgColor); ctx.setLineDash(phase: 0, lengths: [4, 3])
            for e in r.edges where e.isVirtual { line(ctx, e.a, e.b) }
            ctx.setLineDash(phase: 0, lengths: [])
            ctx.setStrokeColor(theme.wall.cgColor); ctx.setLineWidth(CGFloat(layout.defaultThickness) * scale)
            for p in r.partitions { line(ctx, p.0, p.1) }
            if options.furniture { r.furniture.forEach { drawFurniture(ctx, $0.name, $0.outline, avoiding: taken) } }
        }
        for (i, r) in layout.rooms.enumerated() { r.openings.forEach { drawOpening(ctx, $0, floor: theme.roomFill(i).cgColor) } }
        for r in layout.rooms {
            for e in r.edges where e.wallID == options.selectedWall {
                ctx.setStrokeColor(theme.highlight.cgColor); ctx.setLineWidth(4); line(ctx, e.a, e.b)
            }
            if options.dimensions { r.edges.forEach { drawDimension(ctx, $0) } }
            if options.labels { drawLabel(ctx, r) }
        }
    }

    private func wallColor(_ e: LevelLayout.Edge) -> CGColor {
        guard options.quality else { return theme.wall.cgColor }
        return switch e.isMeasured ? .good : e.grade ?? .weak {
        case .good: theme.good.cgColor
        case .medium: theme.medium.cgColor
        case .weak: theme.weak.cgColor
        }
    }
    private func path(_ ctx: CGContext, _ p: [Vec2]) { ctx.beginPath(); ctx.addLines(between: p.map(point)); ctx.closePath() }
    private func fill(_ ctx: CGContext, _ p: [Vec2], _ c: CGColor) { path(ctx, p); ctx.setFillColor(c); ctx.fillPath() }
    private func line(_ ctx: CGContext, _ a: Vec2, _ b: Vec2) {
        ctx.beginPath(); ctx.move(to: point(a)); ctx.addLine(to: point(b)); ctx.strokePath()
    }

    private func drawFurniture(_ ctx: CGContext, _ name: String, _ o: [Vec2], avoiding taken: [CGRect]) {
        path(ctx, o); ctx.setFillColor(theme.furnitureFill.cgColor)
        ctx.setStrokeColor(theme.furnitureStroke.cgColor); ctx.setLineWidth(0.6)
        ctx.drawPath(using: .fillStroke)
        let size = options.fontSize * 0.75, w = CGFloat(max(length(o[1] - o[0]), length(o[2] - o[1]))) * scale
        let c = point((o[0] + o[2]) / 2), tw = Self.width(name, size)
        let box = CGRect(x: c.x - tw / 2, y: c.y - size / 2, width: tw, height: size)
        if tw < w, !taken.contains(where: { $0.intersects(box) }) { text(ctx, name, at: c, size: size, color: theme.secondary.cgColor) }
    }

    private func drawOpening(_ ctx: CGContext, _ o: LevelLayout.PlacedOpening, floor: CGColor) {
        let eps = o.out * (1 / Double(scale))
        if o.opening.kind == .niche {
            // A fülke a fal sávjának szoba felőli bemélyedése; a falat nem töri át.
            let d = o.out * o.nicheDepth
            fill(ctx, [o.a - eps, o.b - eps, o.b + d, o.a + d], floor)
            ctx.setStrokeColor(theme.wall.cgColor); ctx.setLineWidth(0.8)
            ctx.beginPath(); ctx.addLines(between: [o.a, o.a + d, o.b + d, o.b].map(point)); ctx.strokePath()
            return
        }
        let t = o.out * o.thickness
        fill(ctx, [o.a - eps, o.b - eps, o.b + t + eps, o.a + t + eps], floor)
        ctx.setStrokeColor(theme.wall.cgColor); ctx.setLineWidth(0.8)
        line(ctx, o.a, o.a + t); line(ctx, o.b, o.b + t)
        switch o.opening.kind {
        case .window:
            for k in [0.0, 0.5, 1] { line(ctx, o.a + t * k, o.b + t * k) }
        case .opening:
            ctx.setLineDash(phase: 0, lengths: [3, 3]); line(ctx, o.a, o.b); ctx.setLineDash(phase: 0, lengths: [])
        case .niche: break
        case .door:
            guard !o.isDuplicate else { return }
            let w = length(o.b - o.a), tip = o.a - o.out * w
            line(ctx, o.a, tip)
            ctx.setLineWidth(0.5); ctx.beginPath(); ctx.move(to: point(tip))
            let d = normalized(o.b - o.a)
            for k in 1...16 {
                let a = Double(k) / 16 * .pi / 2
                ctx.addLine(to: point(o.a + d * (w * sin(a)) - o.out * (w * cos(a))))
            }
            ctx.strokePath()
        }
    }

    /// A méretfelirat helye és befoglaló téglalapja; nil, ha a fal túl rövid hozzá.
    private func dimension(_ e: LevelLayout.Edge) -> (text: String, mid: Vec2, inset: Vec2, angle: Double, box: CGRect)? {
        let s = Format.number(e.length, 2), size = options.fontSize, w = Self.width(s, size)
        guard CGFloat(e.length) * scale > w + 6 else { return nil }
        let inset = e.out * -Double((size * 0.95) / scale)
        var ang = atan2(e.dir.y, e.dir.x)
        if ang > .pi / 2 + 0.01 { ang -= .pi } else if ang <= -.pi / 2 + 0.01 { ang += .pi }
        let mid = (e.a + e.b) / 2 + inset, p = point(mid)
        let bw = abs(w * cos(ang)) + abs(size * sin(ang)), bh = abs(w * sin(ang)) + abs(size * cos(ang))
        return (s, mid, inset, ang, CGRect(x: p.x - bw / 2, y: p.y - bh / 2, width: bw, height: bh))
    }

    private func drawDimension(_ ctx: CGContext, _ e: LevelLayout.Edge) {
        guard let d = dimension(e) else { return }
        let size = options.fontSize, color = (e.isMeasured ? theme.accent : theme.secondary).cgColor
        let gap = e.dir * Double((Self.width(d.text, size) / 2 + 2) / scale)
        ctx.setStrokeColor(color); ctx.setLineWidth(0.4)
        line(ctx, e.a + d.inset, d.mid - gap); line(ctx, d.mid + gap, e.b + d.inset)
        for p in [e.a + d.inset, e.b + d.inset] {
            let k = (e.dir + e.out) * Double(2 / scale)
            line(ctx, p - k, p + k)
        }
        text(ctx, d.text, at: point(d.mid), size: size, color: color, angle: d.angle)
    }

    private func labelLines(_ r: LevelLayout.PlacedRoom) -> [(String, CGFloat, CGColor)] {
        let f = options.fontSize
        return [(r.room.name, f * 1.25, theme.text.cgColor), (Format.area(r.room.area), f, theme.text.cgColor),
                ("bm: " + Format.meters(r.room.height), f * 0.85, theme.secondary.cgColor)]
    }
    private func plate(_ r: LevelLayout.PlacedRoom) -> CGRect {
        let p = point(r.label), f = options.fontSize
        let w = labelLines(r).map { Self.width($0.0, $0.1) }.max()! + 6
        return CGRect(x: p.x - w / 2, y: p.y - f * 2.2, width: w, height: f * 4.2)
    }
    private func drawLabel(_ ctx: CGContext, _ r: LevelLayout.PlacedRoom) {
        let p = point(r.label), f = options.fontSize
        ctx.setFillColor(theme.plate.cgColor)
        ctx.fill(plate(r))
        for (i, l) in labelLines(r).enumerated() {
            text(ctx, l.0, at: CGPoint(x: p.x, y: p.y + f * 1.3 * CGFloat(i - 1)), size: l.1, color: l.2)
        }
    }

    static func ctLine(_ s: String, _ size: CGFloat, _ color: CGColor = PlanTheme.classic.text.cgColor) -> CTLine {
        let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let at = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color] as [CFString: Any]
        return CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, s as CFString, at as CFDictionary)!)
    }
    static func width(_ s: String, _ size: CGFloat) -> CGFloat { CGFloat(CTLineGetTypographicBounds(ctLine(s, size), nil, nil, nil)) }

    enum Align { case center, left, right }
    func text(_ ctx: CGContext, _ s: String, at p: CGPoint, size: CGFloat, color: CGColor, angle: Double = 0, align: Align = .center) {
        let l = Self.ctLine(s, size, color), w = Self.width(s, size)
        ctx.saveGState(); defer { ctx.restoreGState() }
        ctx.translateBy(x: p.x, y: p.y); ctx.rotate(by: CGFloat(angle)); ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: align == .center ? -w / 2 : align == .left ? 0 : -w, y: -size * 0.35)
        CTLineDraw(l, ctx)
    }
}
