import FloorPlanKit
import SwiftUI

/// Alaprajz nagyítható, mozgatható nézete, a választott színsémával.
struct PlanCanvas: View {
    var rooms: [Room]
    var thickness: Double
    var options = PlanRenderer.Options()
    /// nil: a beállításokban választott séma.
    var theme: PlanTheme?
    /// Sarokszámok (egyetlen szoba nézetében).
    var cornerNumbers = false
    /// Kiemelt átló az első szoba két sarka között.
    var diagonal: (Int, Int)?
    /// Rögzített rajzforgatás és látott terület (elhelyezéskor nem ugrálhat a nézet).
    var rotation: Double?
    var frame: Bounds2?
    var onWall: ((UUID, UUID) -> Void)?
    var onRoom: ((UUID) -> Void)?

    @Environment(ProjectStore.self) private var store
    @State private var layout = LevelLayout(rooms: [])
    @State private var zoom: CGFloat = 1
    @State private var offset = CGSize.zero
    @State private var startZoom: CGFloat?
    @State private var startOffset = CGSize.zero
    @State private var dragStart: CGSize?

    private struct Key: Equatable { var rooms: [Room], thickness: Double, rotation: Double? }

    var body: some View {
        let theme = theme ?? store.theme
        return GeometryReader { geo in
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(theme.background.color))
                let r = renderer(size, theme)
                context.withCGContext { r.draw(in: $0) }
                drawOverlay(context, r)
            }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture(count: 2).exclusively(before: SpatialTapGesture()).onEnded { value in
                switch value {
                case .first: withAnimation { reset() }
                case .second(let tap): hit(tap.location, size: geo.size)
                }
            })
            .simultaneousGesture(magnify)
            .simultaneousGesture(drag, including: zoom > 1 ? .all : .subviews)
        }
        .clipped()
        .onChange(of: Key(rooms: rooms, thickness: thickness, rotation: rotation), initial: true) { _, key in
            var l = LevelLayout(rooms: key.rooms, defaultThickness: key.thickness)
            if let wanted = key.rotation { l = l.rotated(by: wanted - l.rotation) }
            layout = l
        }
        .accessibilityElement()
        .accessibilityLabel(summary)
        .accessibilityHint("Két ujjal nagyítható, dupla koppintásra visszaáll. A szobák a listából is megnyithatók.")
        .accessibilityAddTraits(.isImage)
    }

    private var summary: String {
        "Alaprajz. " + rooms.map { "\($0.name), \(Format.area($0.area))" }.joined(separator: "; ")
    }

    private func renderer(_ size: CGSize, _ theme: PlanTheme) -> PlanRenderer {
        let bounds = frame ?? layout.bounds
        let s = bounds.size, pad: CGFloat = 24
        let fit = bounds.isEmpty ? 1 : max(1, min((size.width - 2 * pad) / CGFloat(max(s.x, 0.1)), (size.height - 2 * pad) / CGFloat(max(s.y, 0.1))))
        let scale = fit * zoom
        var x = (size.width - CGFloat(s.x) * fit) / 2 * zoom + offset.width
        var y = (size.height - CGFloat(s.y) * fit) / 2 * zoom + offset.height
        if !bounds.isEmpty, !layout.bounds.isEmpty {
            x += CGFloat(layout.bounds.min.x - bounds.min.x) * scale
            y += CGFloat(layout.bounds.min.y - bounds.min.y) * scale
        }
        var opt = options
        opt.fontSize = 10
        opt.theme = theme
        return PlanRenderer(layout: layout, options: opt, scale: scale, origin: CGPoint(x: x, y: y))
    }

    private func drawOverlay(_ context: GraphicsContext, _ r: PlanRenderer) {
        guard let first = layout.rooms.first else { return }
        let c = first.corners
        if let (i, j) = diagonal, c.indices.contains(i), c.indices.contains(j) {
            var path = Path()
            path.move(to: r.point(c[i])); path.addLine(to: r.point(c[j]))
            context.stroke(path, with: .color(.orange), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
        }
        guard cornerNumbers else { return }
        for (i, p) in c.enumerated() {
            let q = r.point(p)
            context.fill(Path(ellipseIn: CGRect(x: q.x - 9, y: q.y - 9, width: 18, height: 18)), with: .color(r.options.theme.highlight.color))
            context.draw(Text("\(i + 1)").font(.system(size: 11, weight: .bold)).foregroundStyle(r.options.theme.background.color), at: q)
        }
    }

    private func hit(_ location: CGPoint, size: CGSize) {
        let r = renderer(size, theme ?? store.theme), p = r.plan(location)
        if let onWall, let w = layout.wall(at: p, tolerance: Double(18 / r.scale)) { onWall(w.room, w.wall) }
        else if let id = layout.room(at: p) { onRoom?(id) }
    }

    private func reset() { zoom = 1; offset = .zero }

    private var magnify: some Gesture {
        MagnifyGesture()
            .onChanged { v in
                if startZoom == nil { startZoom = zoom; startOffset = offset }
                let new = min(12, max(1, startZoom! * v.magnification)), k = new / startZoom!
                let a = v.startLocation
                zoom = new
                offset = CGSize(width: a.x - (a.x - startOffset.width) * k, height: a.y - (a.y - startOffset.height) * k)
            }
            .onEnded { _ in startZoom = nil; dragStart = nil; if zoom <= 1.01 { withAnimation { reset() } } }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { v in
                guard startZoom == nil else { dragStart = nil; return }
                let start = dragStart ?? CGSize(width: offset.width - v.translation.width, height: offset.height - v.translation.height)
                dragStart = start
                offset = CGSize(width: start.width + v.translation.width, height: start.height + v.translation.height)
            }
            .onEnded { _ in dragStart = nil }
    }
}

extension LevelLayout {
    /// A rajz tengelyhez forgatásának szöge (egy elhelyezett falból visszaszámolva).
    var rotation: Double {
        guard let r = rooms.first, r.corners.count > 1 else { return 0 }
        let a = r.room.placement.apply(r.room.corners[0]), b = r.room.placement.apply(r.room.corners[1])
        let d0 = b - a, d1 = r.corners[1] - r.corners[0]
        return atan2(cross(d0, d1), dot(d0, d1))
    }

    func rotated(by angle: Double) -> LevelLayout {
        guard abs(angle) > 1e-9 else { return self }
        let t = Rigid2(angle: angle)
        var out = self
        out.bounds = Bounds2()
        for i in out.rooms.indices {
            var r = out.rooms[i]
            r.corners = r.corners.map(t.apply)
            r.label = t.apply(r.label)
            r.partitions = r.partitions.map { (t.apply($0.0), t.apply($0.1)) }
            r.furniture = r.furniture.map { ($0.name, $0.outline.map(t.apply)) }
            for k in r.edges.indices {
                r.edges[k].a = t.apply(r.edges[k].a); r.edges[k].b = t.apply(r.edges[k].b)
                r.edges[k].quad = r.edges[k].quad.map(t.apply)
                out.bounds.add(r.edges[k].a)
                if !r.edges[k].isVirtual { r.edges[k].quad.forEach { out.bounds.add($0) } }
            }
            for k in r.openings.indices {
                r.openings[k].a = t.apply(r.openings[k].a); r.openings[k].b = t.apply(r.openings[k].b)
                r.openings[k].out = t.rotate(r.openings[k].out)
            }
            out.rooms[i] = r
        }
        return out
    }
}
