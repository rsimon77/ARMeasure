import FloorPlanKit
import SwiftUI

/// A szerkesztő rajza. A színek a választott sémából, a kijelölés a séma kiemelőszíne.
@MainActor
struct ContourDrawing {
    let model: ContourModel
    let room: Room
    let theme: PlanTheme

    private var pr: ContourProjection { model.projection }
    private var tint: Color { theme.tint }

    private func line(_ points: [CGPoint], closed: Bool = false) -> Path {
        var p = Path()
        p.addLines(points)
        if closed { p.closeSubpath() }
        return p
    }
    private func mark(_ context: GraphicsContext, _ p: CGPoint, _ r: Double, fill: Color, stroke: Color) {
        let c = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        context.fill(c, with: .color(fill))
        context.stroke(c, with: .color(stroke), lineWidth: 1.5)
    }

    func draw(_ context: GraphicsContext, size: CGSize) {
        let background = theme.background.color
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(background))
        let c = room.corners.map(pr.point), n = c.count
        guard n >= 3 else { return }
        context.fill(line(c, closed: true), with: .color(theme.roomFill(0).color))
        model.underlay?.draw(in: context, pr)
        // Az eredeti (szerkesztés előtti) kontúr halványan.
        if room.original != nil, let base = model.base, base.corners != room.corners {
            context.stroke(line(base.corners.map(pr.point), closed: true), with: .color(theme.secondary.color.opacity(0.7)),
                           style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        }
        if model.showFurniture { drawFurniture(context) }
        for i in 0..<n {
            let on = model.wallIndex == i
            context.stroke(line([c[i], c[(i + 1) % n]]), with: .color(on ? tint : theme.wall.color),
                           style: StrokeStyle(lineWidth: on ? 6 : 3, lineCap: .round, dash: room.walls[i].isVirtual ? [7, 5] : []))
        }
        drawOpenings(context)
        drawSuggestions(context)
        drawDimensions(context, c)
        for (i, p) in c.enumerated() {
            let on = model.cornerIndex == i
            mark(context, p, on ? 7 : 4.5, fill: on ? tint : background, stroke: tint)
            var text = context
            text.opacity = 0.8
            let out = corner(i)
            text.draw(Text("\(i + 1)").font(.system(size: 9, weight: .bold)).foregroundStyle(theme.secondary.color),
                      at: CGPoint(x: p.x + out.x * 13, y: p.y + out.y * 13))
        }
        drawGuides(context, c, size)
        drawScale(context, size: size)
    }

    /// A sarok kifelé mutató iránya a képernyőn (a sorszámnak).
    private func corner(_ i: Int) -> Vec2 {
        let n = room.corners.count
        let v = model.turn.rotate(room.outwardNormal(i) + room.outwardNormal((i + n - 1) % n))
        return normalized(v)
    }

    private func drawFurniture(_ context: GraphicsContext) {
        for f in room.furniture {
            let on = model.furniture?.id == f.id
            let p = line(f.outline.map(pr.point), closed: true)
            context.fill(p, with: .color(theme.furnitureFill.color.opacity(0.65)))
            context.stroke(p, with: .color(on ? tint : theme.furnitureStroke.color), lineWidth: on ? 2 : 1)
            let label = context.resolve(Text(f.name).font(.system(size: 10)).foregroundStyle(theme.secondary.color))
            let s = label.measure(in: CGSize(width: 200, height: 30))
            if on || s.width < max(f.size.x, f.size.y) * pr.scale, s.height < min(f.size.x, f.size.y) * pr.scale + 6 {
                context.draw(label, at: pr.point(f.center))
            }
            // Az eleje (a forgatás iránya) látsszon.
            if on {
                let h = model.handles(f)
                context.stroke(line([h.top, h.rotate]), with: .color(tint), lineWidth: 1)
                mark(context, h.rotate, 6, fill: theme.background.color, stroke: tint)
                for c in h.corners {
                    let r = Path(CGRect(x: c.at.x - 4, y: c.at.y - 4, width: 8, height: 8))
                    context.fill(r, with: .color(theme.background.color))
                    context.stroke(r, with: .color(tint), lineWidth: 1.5)
                }
            }
        }
    }

    private func drawOpenings(_ context: GraphicsContext) {
        for o in room.openings {
            guard let s = room.openingSpan(o.id) else { continue }
            let a = room.corners[s.wall], u = normalized(room.corners[(s.wall + 1) % room.corners.count] - a), out = room.outwardNormal(s.wall)
            let p = a + u * s.start, q = a + u * s.end, w = s.end - s.start
            let on = model.opening?.id == o.id
            let color = on ? tint : theme.wall.color
            func stroke(_ pts: [Vec2], _ width: Double = 1.2, dash: [CGFloat] = []) {
                context.stroke(line(pts.map(pr.point)), with: .color(color), style: StrokeStyle(lineWidth: width, dash: dash))
            }
            if o.kind == .niche {
                let d = out * (o.depth ?? 0.15)
                stroke([p, p + d, q + d, q], on ? 2.5 : 1.5)
            } else {
                // A fal megszakítása, két káva és a típus jele.
                context.stroke(line([pr.point(p), pr.point(q)]), with: .color(theme.background.color), lineWidth: 5)
                let t = out * 0.1
                stroke([p - out * 0.03, p + t], 2); stroke([q - out * 0.03, q + t], 2)
                switch o.kind {
                case .window: for k in [0.0, 0.5, 1] { stroke([p + t * k, q + t * k], on ? 2 : 1) }
                case .opening: stroke([p, q], on ? 2.5 : 1.2, dash: [5, 4])
                case .door:
                    stroke([p, p - out * w], on ? 2.5 : 1.5)
                    stroke((0...16).map { k in
                        let x = Double(k) / 16 * .pi / 2
                        return p + u * (w * sin(x)) - out * (w * cos(x))
                    }, 0.8)
                case .niche: break
                }
            }
            if on { for e in [p, q] { mark(context, pr.point(e), 5, fill: theme.background.color, stroke: tint) } }
        }
    }

    private func drawSuggestions(_ context: GraphicsContext) {
        for (k, s) in (room.suggestions ?? []).enumerated() {
            let o = room.outline(of: s)
            guard o.count == 4 else { continue }
            let p = line(o.map(pr.point), closed: true), on = model.suggestion?.id == s.id
            context.fill(p, with: .color(.orange.opacity(on ? 0.4 : 0.15)))
            context.stroke(p, with: .color(.orange), style: StrokeStyle(lineWidth: on ? 3 : 1.5, dash: [5, 4]))
            let m = pr.point((o[1] + o[2]) / 2)
            mark(context, m, 8, fill: .orange, stroke: .orange)
            context.draw(Text("\(k + 1)").font(.system(size: 10, weight: .bold)).foregroundStyle(.white), at: m)
        }
    }

    private func drawDimensions(_ context: GraphicsContext, _ c: [CGPoint]) {
        let n = c.count, fine = pr.scale >= 250
        for i in 0..<n {
            let a = c[i], b = c[(i + 1) % n]
            guard hypot(b.x - a.x, b.y - a.y) > 30 else { continue }
            let normal = model.turn.rotate(room.outwardNormal(i))
            var angle = atan2(b.y - a.y, b.x - a.x)
            if angle > .pi / 2 + 0.01 { angle -= .pi } else if angle <= -.pi / 2 + 0.01 { angle += .pi }
            var text = context
            text.translateBy(x: (a.x + b.x) / 2 - normal.x * 14, y: (a.y + b.y) / 2 - normal.y * 14)
            text.rotate(by: .radians(angle))
            let color = model.wallIndex == i ? tint : theme.text.color
            let label = text.resolve(Text(Format.number(room.wallLength(i), fine ? 3 : 2)).font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(color))
            let s = label.measure(in: CGSize(width: 200, height: 40))
            text.fill(Path(CGRect(x: -s.width / 2 - 2, y: -s.height / 2, width: s.width + 4, height: s.height)), with: .color(theme.plate.color))
            text.draw(label, at: .zero)
        }
    }

    /// Illesztés jelzése húzás közben.
    private func drawGuides(_ context: GraphicsContext, _ c: [CGPoint], _ size: CGSize) {
        guard !model.snap.isEmpty, case .corner(let k) = model.dragHit, c.indices.contains(k) else { return }
        let p = c[k]
        let style = StrokeStyle(lineWidth: 0.8, dash: [2, 3])
        if model.snap.contains("x") { context.stroke(line([CGPoint(x: p.x, y: 0), CGPoint(x: p.x, y: size.height)]), with: .color(tint), style: style) }
        if model.snap.contains("y") { context.stroke(line([CGPoint(x: 0, y: p.y), CGPoint(x: size.width, y: p.y)]), with: .color(tint), style: style) }
    }

    /// Lépték: kerek hosszúság kb. 120 pontos vonallal.
    private func drawScale(_ context: GraphicsContext, size: CGSize) {
        let length = [5.0, 2, 1, 0.5, 0.2, 0.1, 0.05, 0.02, 0.01].first { $0 * pr.scale <= 140 } ?? 0.01
        let w = length * pr.scale, y = size.height - 16.0, x = 14.0
        context.fill(Path(CGRect(x: x - 6, y: y - 18, width: max(w, 40) + 12, height: 28)), with: .color(theme.plate.color))
        context.stroke(line([CGPoint(x: x, y: y - 5), CGPoint(x: x, y: y), CGPoint(x: x + w, y: y), CGPoint(x: x + w, y: y - 5)]),
                       with: .color(theme.text.color), lineWidth: 1.5)
        let text = length < 1 ? "\(Format.number(length * 100, 0)) cm" : "\(Format.number(length, 0)) m"
        context.draw(Text(text).font(.system(size: 10)).foregroundStyle(theme.text.color), at: CGPoint(x: x + w / 2, y: y - 9))
    }
}
