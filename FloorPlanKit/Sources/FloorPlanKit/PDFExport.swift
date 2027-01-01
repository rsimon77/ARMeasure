import CoreGraphics
import Foundation
import ImageIO

public enum PaperSize: String, CaseIterable, Sendable {
    case a4 = "A4", a3 = "A3"
    /// Álló méret milliméterben.
    var mm: (Double, Double) { self == .a4 ? (210, 297) : (297, 420) }
}

public enum PDFExport {
    static let mm = 72 / 25.4
    static let scales = [20, 25, 50, 75, 100, 125, 150, 200, 250, 500, 1000]
    static let margin = 12.0, footer = 24.0, header = 14.0

    public struct Fit: Sendable, Equatable { public var scale: Int, landscape: Bool, matchesRequest: Bool }

    /// A kért léptéket adja, ha a rajz elfér; különben a legnagyobb elférő szabványos léptéket.
    public static func fit(_ size: Vec2, paper: PaperSize, requested: Int?) -> Fit {
        let options: [(Bool, Double, Double)] = [(false, paper.mm.0, paper.mm.1), (true, paper.mm.1, paper.mm.0)]
        func ok(_ s: Int) -> Bool? {
            options.first { size.x * 1000 / Double(s) <= $0.1 - 2 * margin && size.y * 1000 / Double(s) <= $0.2 - 2 * margin - header - footer }?.0
        }
        if let r = requested, let l = ok(r) { return Fit(scale: r, landscape: l, matchesRequest: true) }
        for s in scales { if let l = ok(s) { return Fit(scale: s, landscape: l, matchesRequest: requested == nil) } }
        return Fit(scale: scales.last!, landscape: size.x > size.y, matchesRequest: false)
    }

    public static func make(_ project: Project, paper: PaperSize, scale: Int?, thickness: Double, options: PlanRenderer.Options) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: paper.mm.0 * mm, height: paper.mm.1 * mm)
        guard let consumer = CGDataConsumer(data: data), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        for level in project.levels where !level.rooms.isEmpty {
            let layout = LevelLayout(rooms: level.rooms, defaultThickness: thickness)
            let f = fit(layout.bounds.size, paper: paper, requested: scale)
            let W = (f.landscape ? paper.mm.1 : paper.mm.0) * mm, H = (f.landscape ? paper.mm.0 : paper.mm.1) * mm
            var page = CGRect(x: 0, y: 0, width: W, height: H)
            ctx.beginPage(mediaBox: &page)
            let theme = options.theme, ink = theme.text.cgColor, gray = theme.secondary.cgColor
            ctx.setFillColor(theme.background.cgColor); ctx.fill(page)
            ctx.translateBy(x: 0, y: H); ctx.scaleBy(x: 1, y: -1)
            let ppm = 1000 / Double(f.scale) * mm, m = margin * mm
            let area = CGRect(x: m, y: m + header * mm, width: W - 2 * m, height: H - 2 * m - (header + footer) * mm)
            let sz = layout.bounds.size * ppm
            var opt = options
            opt.fontSize = 7; opt.selectedWall = nil
            let r = PlanRenderer(layout: layout, options: opt, scale: ppm, origin: CGPoint(x: area.midX - sz.x / 2, y: area.midY - sz.y / 2))
            r.draw(in: ctx)

            r.text(ctx, "\(project.name) – \(level.name)", at: CGPoint(x: m, y: m + 6), size: 15, color: ink, align: .left)
            let date = Date.now.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).locale(Format.locale))
            r.text(ctx, date, at: CGPoint(x: W - m, y: m + 6), size: 9, color: gray, align: .right)
            let y = H - m - footer * mm + 14
            ctx.setStrokeColor(gray); ctx.setLineWidth(0.5)
            ctx.move(to: CGPoint(x: m, y: y - 8)); ctx.addLine(to: CGPoint(x: W - m, y: y - 8)); ctx.strokePath()
            r.text(ctx, "Méretarány: 1:\(f.scale) (\(paper.rawValue), 100%-os nyomtatásnál)", at: CGPoint(x: m, y: y + 4), size: 9, color: ink, align: .left)
            r.text(ctx, "Szint alapterülete: " + Format.area(level.area), at: CGPoint(x: m, y: y + 17), size: 9, color: ink, align: .left)
            r.text(ctx, "Méretek méterben. \(theme.measuredName): kézi vagy AR-méréssel pontosított. \(theme.scannedName): szkennelt.", at: CGPoint(x: m, y: y + 30), size: 7, color: gray, align: .left)
            // Méretarány-léc
            let unit = [0.5, 1, 2, 5, 10, 20].first { $0 * ppm >= 24 } ?? 20
            let x0 = W - m - 4 * unit * ppm - 14
            for k in 0..<4 {
                let q = CGRect(x: x0 + Double(k) * unit * ppm, y: y + 2, width: unit * ppm, height: 5)
                ctx.setFillColor(k % 2 == 0 ? ink : theme.background.cgColor); ctx.setStrokeColor(ink)
                ctx.addRect(q); ctx.drawPath(using: .fillStroke)
            }
            for k in [0, 2, 4] {
                r.text(ctx, Format.number(Double(k) * unit, 0) + (k == 4 ? " m" : ""), at: CGPoint(x: x0 + Double(k) * unit * ppm, y: y + 15), size: 7, color: ink)
            }
            ctx.endPage()
        }
        ctx.closePDF()
        return data as Data
    }

    public static func png(_ level: Level, thickness: Double, options: PlanRenderer.Options, longSide: Double = 3000) -> Data? {
        let layout = LevelLayout(rooms: level.rooms, defaultThickness: thickness)
        let s = layout.bounds.size, big = max(s.x, s.y)
        guard big > 0 else { return nil }
        let pad = 80.0, ppm = (longSide - 2 * pad) / big
        let w = Int(s.x * ppm + 2 * pad), h = Int(s.y * ppm + 2 * pad)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(options.theme.background.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
        var opt = options
        opt.fontSize = min(34, max(14, ppm * 0.13)); opt.selectedWall = nil
        PlanRenderer(layout: layout, options: opt, scale: ppm, origin: CGPoint(x: pad, y: pad)).draw(in: ctx)
        let out = NSMutableData()
        guard let img = ctx.makeImage(), let d = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(d, img, nil)
        return CGImageDestinationFinalize(d) ? out as Data : nil
    }
}
