import FloorPlanKit
import SwiftUI

extension DetailSuggestion {
    /// Ennyi fölött alapból elfogadásra jelöljük.
    var isCertain: Bool { confidence >= 0.7 }
    private func cm(_ v: Double) -> String { Format.number(v * 100, 0) }
    var title: String {
        switch kind {
        case .niche: "Falfülke \(cm(width)) × \(cm(height)) cm, \(cm(depth)) cm mély"
        case .recess: "Beugrás \(cm(width)) cm széles, \(cm(depth)) cm mély"
        case .projection: "Pillér \(cm(width)) cm széles, \(cm(depth)) cm mély"
        }
    }
    var subtitle: String {
        (kind == .niche ? "Alja \(cm(sill)) cm-re a padlótól · " : "") + (isCertain ? "biztos" : "bizonytalan, ellenőrizd")
    }
}

extension Room {
    /// A javaslat téglalapja a kiegyenlített (`corners`) koordinátákban: a, a mélyben, b a mélyben, b.
    func outline(of s: DetailSuggestion) -> [Vec2] {
        let c = scannedCorners, n = c.count
        guard n >= 3, corners.count == n else { return [] }
        let mid = (s.a + s.b) / 2
        let i = (0..<n).min { Polygon.distance(mid, toSegment: c[$0], c[($0 + 1) % n]) < Polygon.distance(mid, toSegment: c[$1], c[($1 + 1) % n]) }!
        let j = (i + 1) % n, wall = c[j] - c[i], l2 = max(1e-9, dot(wall, wall))
        func moved(_ p: Vec2) -> Vec2 {
            let t = max(0, min(1, dot(p - c[i], wall) / l2))
            return p + (corners[i] - c[i]) * (1 - t) + (corners[j] - c[j]) * t
        }
        let a = moved(s.a), b = moved(s.b)
        let v = outwardNormal(i) * (s.kind == .projection ? -s.depth : s.depth)
        return [a, a + v, b + v, b]
    }

    /// A fal kifelé mutató egységnormálisa.
    func outwardNormal(_ i: Int) -> Vec2 {
        let d = normalized(corners[(i + 1) % corners.count] - corners[i])
        return Polygon.signedArea(corners) > 0 ? Vec2(d.y, -d.x) : Vec2(-d.y, d.x)
    }
}

/// Kis alaprajz a felismert részletekkel, a listával egyező sorszámokkal.
struct SuggestionPlan: View {
    let room: Room
    let suggestions: [DetailSuggestion]
    var selected: Set<UUID>

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            let turn = Rigid2(angle: -dominantAngle(room.corners))
            let outlines = suggestions.map { room.outline(of: $0).map(turn.apply) }
            let corners = room.corners.map(turn.apply)
            let bounds = Bounds2(corners + outlines.flatMap { $0 })
            guard !bounds.isEmpty else { return }
            let pad = 16.0
            let scale = min((size.width - 2 * pad) / max(bounds.size.x, 0.1), (size.height - 2 * pad) / max(bounds.size.y, 0.1))
            func point(_ p: Vec2) -> CGPoint {
                CGPoint(x: size.width / 2 + (p.x - bounds.center.x) * scale, y: size.height / 2 + (p.y - bounds.center.y) * scale)
            }
            var wall = Path()
            wall.addLines(corners.map(point)); wall.closeSubpath()
            context.stroke(wall, with: .color(.black), lineWidth: 2)
            for (i, s) in suggestions.enumerated() where outlines[i].count == 4 {
                let on = selected.contains(s.id), o = outlines[i]
                var path = Path()
                path.addLines(o.map(point))
                context.fill(path, with: .color(on ? .orange.opacity(0.35) : .gray.opacity(0.15)))
                context.stroke(path, with: .color(on ? .orange : .gray), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                // A sorszám a szoba belseje felé, hogy ne takarja a részletet.
                let c = point((o[0] + o[3]) / 2), middle = point(bounds.center)
                let d = max(1, hypot(middle.x - c.x, middle.y - c.y))
                let q = CGPoint(x: c.x + (middle.x - c.x) / d * 16, y: c.y + (middle.y - c.y) / d * 16)
                context.fill(Path(ellipseIn: CGRect(x: q.x - 9, y: q.y - 9, width: 18, height: 18)), with: .color(on ? .orange : .gray))
                context.draw(Text("\(i + 1)").font(.system(size: 11, weight: .bold)).foregroundStyle(.white), at: q)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Alaprajz \(suggestions.count) felismert részlettel")
    }
}

struct SuggestionText: View {
    let number: Int
    let suggestion: DetailSuggestion
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(number). \(suggestion.title)").font(.subheadline)
            Text(suggestion.subtitle).font(.caption).foregroundStyle(suggestion.isCertain ? Color.secondary : .orange)
        }
    }
}

/// Az ellenőrző kártya listája: kapcsolóval választható, mit vegyen fel az app.
struct SuggestionPicker: View {
    let room: Room
    let suggestions: [DetailSuggestion]
    @Binding var selected: Set<UUID>

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text("Felismert részletek").font(.headline)
            SuggestionPlan(room: room, suggestions: suggestions, selected: selected)
                .frame(height: 130).clipShape(.rect(cornerRadius: 10))
            ForEach(Array(suggestions.enumerated()), id: \.element.id) { i, s in
                Toggle(isOn: Binding(get: { selected.contains(s.id) }, set: { on in
                    if on { selected.insert(s.id) } else { selected.remove(s.id) }
                })) { SuggestionText(number: i + 1, suggestion: s) }
            }
        }
    }
}

/// Listában a rendszer a címke ikonját kiemelőszínűre festi, így kitöltött gombon láthatatlan lenne; itt a gomb szövegszínét kapja.
struct ButtonLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) { configuration.icon.foregroundStyle(.white); configuration.title }
    }
}
