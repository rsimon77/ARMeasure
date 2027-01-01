import FloorPlanKit
import SwiftUI

/// A teljes szint alaprajza: kijelölés, nagyítás, mozgatás, szobák elhelyezése.
struct PlanView: View {
    let level: Level

    /// Rajzkoordináta → képernyő.
    private struct Camera: Equatable {
        var scale: CGFloat, origin: CGPoint
        func screen(_ p: Vec2) -> CGPoint { CGPoint(x: origin.x + CGFloat(p.x) * scale, y: origin.y + CGFloat(p.y) * scale) }
        func plan(_ p: CGPoint) -> Vec2 { Vec2(Double((p.x - origin.x) / scale), Double((p.y - origin.y) / scale)) }
    }
    private enum Drag: Equatable {
        case pan(Camera)
        case move(room: UUID)
        case rotate(room: UUID, center: Vec2)
    }

    @Environment(Workspace.self) private var workspace
    @Environment(ProjectStore.self) private var store
    @AppStorage("terv.meretek") private var dimensions = true
    @AppStorage("terv.butorok") private var furniture = true
    @AppStorage("terv.minoseg") private var quality = false

    /// nil: a teljes szint kitölti a nézetet.
    @State private var camera: Camera?
    @State private var size = CGSize(width: 800, height: 600)
    /// Elhelyezés közben rögzített rajzforgatás, hogy a nézet ne ugráljon.
    @State private var lockedRotation: Double?
    @State private var drag: Drag?
    /// Húzás közbeni mozgatás (tárolt koordinátákban); elengedéskor mentjük.
    @State private var preview: Rigid2?
    @State private var hover: CGPoint?
    @State private var monitor: Any?
    @FocusState private var focused: Bool

    private var rotation: Double {
        lockedRotation ?? LevelLayout(rooms: level.rooms, defaultThickness: store.settings.defaultThickness).rotation
    }

    private func layout(_ rooms: [Room]) -> LevelLayout {
        let l = LevelLayout(rooms: rooms, defaultThickness: store.settings.defaultThickness)
        guard let lockedRotation else { return l }
        return l.rotated(by: lockedRotation - l.rotation)
    }

    /// A kijelölt szobával együtt mozgó szobák.
    private func group(_ id: UUID) -> Set<UUID> {
        let all = workspace.project?.levels.flatMap(\.rooms) ?? []
        guard workspace.placeTogether, let origin = all.first(where: { $0.id == id })?.originID else { return [id] }
        return Set(all.filter { $0.originID == origin }.map(\.id))
    }

    private var shownRooms: [Room] {
        guard let preview, let id = dragRoom else { return level.rooms }
        let moving = group(id)
        return level.rooms.map { r in
            var r = r
            if moving.contains(r.id) { r.placement = r.placement.then(preview) }
            return r
        }
    }

    private var dragRoom: UUID? {
        switch drag {
        case .move(let r), .rotate(let r, _): r
        default: nil
        }
    }

    private func fit(_ layout: LevelLayout, _ size: CGSize) -> Camera {
        let b = layout.bounds, pad: CGFloat = 32
        guard !b.isEmpty else { return Camera(scale: 80, origin: .zero) }
        let scale = max(1, min((size.width - 2 * pad) / CGFloat(max(b.size.x, 0.1)), (size.height - 2 * pad) / CGFloat(max(b.size.y, 0.1))))
        return Camera(scale: scale, origin: CGPoint(x: size.width / 2 - CGFloat(b.center.x) * scale, y: size.height / 2 - CGFloat(b.center.y) * scale))
    }

    /// Forgatófogantyú a kijelölt szoba fölött.
    private func handle(_ layout: LevelLayout, _ camera: Camera) -> (center: Vec2, top: CGPoint, knob: CGPoint)? {
        guard workspace.placing, let r = layout.rooms.first(where: { $0.room.id == workspace.roomID }) else { return nil }
        let b = Bounds2(r.corners), c = b.center
        let top = camera.screen(Vec2(c.x, b.min.y))
        var knob = CGPoint(x: top.x, y: top.y - 30)
        if case .rotate(_, _) = drag, let hover { knob = hover }
        return (c, top, knob)
    }

    var body: some View {
        let theme = store.theme
        let layout = layout(shownRooms)
        let camera = camera ?? fit(layout, size)
        return Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(theme.background.color))
            guard !layout.bounds.isEmpty else { return }
            var options = PlanRenderer.Options()
            options.dimensions = dimensions; options.furniture = furniture; options.quality = quality
            options.theme = theme; options.fontSize = 11; options.selectedWall = workspace.wallID
            let renderer = PlanRenderer(layout: layout, options: options, scale: camera.scale, origin: camera.screen(layout.bounds.min))
            context.withCGContext { renderer.draw(in: $0) }
            if let r = layout.rooms.first(where: { $0.room.id == workspace.roomID }) {
                var path = Path()
                path.addLines(r.corners.map(camera.screen)); path.closeSubpath()
                context.fill(path, with: .color(theme.highlight.color.opacity(0.10)))
                if workspace.wallID == nil { context.stroke(path, with: .color(theme.highlight.color), lineWidth: 2) }
            }
            if let h = handle(layout, camera) {
                var line = Path()
                line.move(to: h.top); line.addLine(to: h.knob)
                context.stroke(line, with: .color(theme.highlight.color), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                context.fill(Path(ellipseIn: CGRect(x: h.knob.x - 9, y: h.knob.y - 9, width: 18, height: 18)), with: .color(theme.highlight.color))
                context.draw(Text(Image(systemName: "arrow.triangle.2.circlepath")).font(.system(size: 10, weight: .bold))
                    .foregroundStyle(theme.background.color), at: h.knob)
            }
        }
        .contentShape(Rectangle())
        .gesture(pointer)
        .onContinuousHover { phase in
            switch phase {
            case .active(let p): hover = p
            case .ended: hover = nil
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], phases: [.down, .repeat]) { nudge($0) }
        .onKeyPress(.escape) {
            if workspace.placing { workspace.placing = false }
            else if workspace.wallID != nil { workspace.wallID = nil }
            else if workspace.roomID != nil { workspace.roomID = nil }
            else { return .ignored }
            return .handled
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .clipped()
        .overlay(alignment: .bottom) { if workspace.placing { placingHint } }
        .onChange(of: workspace.placing, initial: true) { _, placing in
            if placing {
                lockedRotation = rotation
                self.camera = fit(self.layout(level.rooms), size)
                focused = true
            } else if lockedRotation != nil {
                lockedRotation = nil
                self.camera = nil
            }
        }
        .onChange(of: workspace.zoomRequest, initial: true) { _, request in
            guard let request else { return }
            switch request {
            case .fit: self.camera = workspace.placing ? fit(self.layout(level.rooms), size) : nil
            case .zoomIn: zoom(by: 1.25, around: CGPoint(x: size.width / 2, y: size.height / 2))
            case .zoomOut: zoom(by: 0.8, around: CGPoint(x: size.width / 2, y: size.height / 2))
            }
            workspace.zoomRequest = nil
        }
        .onAppear {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { event in
                MainActor.assumeIsolated { handle(event) } ? nil : event
            }
        }
        .onDisappear { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil }
        .accessibilityElement()
        .accessibilityLabel("Alaprajz. " + level.rooms.map { "\($0.name), \(Format.area($0.area))" }.joined(separator: "; "))
        .accessibilityHint("A szobák az oldalsávban is kijelölhetők.")
        .accessibilityAddTraits(.isImage)
    }

    private var placingHint: some View {
        HStack(spacing: 12) {
            Text(workspace.room.map { "Mozgatás: \($0.name) · nyilak 1 cm, ⌥ 1 mm, ⇧ 10 cm · ⌘ húzás: illesztés nélkül" }
                 ?? "Kattints egy szobára, majd húzd a helyére.")
                .font(.callout)
            Button("Kész") { workspace.placing = false }.controlSize(.small)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(.regularMaterial, in: Capsule())
        .padding(10)
    }

    // MARK: Egér

    private var pointer: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                hover = v.location
                if drag == nil {
                    guard hypot(v.translation.width, v.translation.height) > 3 else { return }
                    begin(v.startLocation)
                }
                update(v)
            }
            .onEnded { v in
                if drag == nil { click(v.location) }
                else if let preview, let room = dragRoom, preview != Rigid2() {
                    if case .rotate = drag { workspace.move(room: room, by: preview, name: "Szoba forgatása") }
                    else { workspace.move(room: room, by: preview, name: "Szoba mozgatása") }
                }
                drag = nil; preview = nil
            }
    }

    private func begin(_ start: CGPoint) {
        focused = true
        let layout = layout(level.rooms), camera = camera ?? fit(layout, size)
        if workspace.placing {
            if let h = handle(layout, camera), let room = workspace.roomID, hypot(start.x - h.knob.x, start.y - h.knob.y) < 14 {
                drag = .rotate(room: room, center: h.center)
                return
            }
            if let room = layout.room(at: camera.plan(start)) {
                workspace.select(project: workspace.projectID, level: level.id, room: room)
                drag = .move(room: room)
                return
            }
        }
        drag = .pan(camera)
    }

    private func update(_ v: DragGesture.Value) {
        switch drag {
        case .pan(let from):
            camera = Camera(scale: from.scale, origin: CGPoint(x: from.origin.x + v.translation.width, y: from.origin.y + v.translation.height))
        case .move(let room):
            guard let camera else { return }
            var d = Vec2(Double(v.translation.width / camera.scale), Double(v.translation.height / camera.scale))
            let back = Rigid2(angle: -rotation)
            if !NSEvent.modifierFlags.contains(.command) {
                let moving = group(room)
                let moved = level.rooms.map { r in
                    var r = r
                    if moving.contains(r.id) { r.placement = r.placement.then(Rigid2(offset: back.rotate(d))) }
                    return r
                }
                let l = layout(moved)
                d += Snapping.offset(moving: l.rooms.filter { moving.contains($0.room.id) }, fixed: l.rooms.filter { !moving.contains($0.room.id) },
                                     thickness: store.settings.defaultThickness, tolerance: Double(10 / camera.scale))
            }
            preview = Rigid2(offset: back.rotate(d))
        case .rotate(let room, let center):
            guard let camera, let r = level.rooms.first(where: { $0.id == room }) else { return }
            let a = camera.plan(v.startLocation) - center, b = camera.plan(v.location) - center
            var angle = atan2(cross(a, b), dot(a, b))
            let step = (NSEvent.modifierFlags.contains(.shift) ? 15.0 : 1.0) * .pi / 180
            angle = (angle / step).rounded() * step
            // A rajzbeli középpont vissza a tárolt koordinátákba: a szoba saját befoglalójának közepe.
            preview = .rotation(angle, around: storedCenter(r))
        case nil: break
        }
    }

    private func storedCenter(_ r: Room) -> Vec2 {
        let t = Rigid2(angle: rotation)
        let c = Bounds2(r.corners.map { t.apply(r.placement.apply($0)) }).center
        return Rigid2(angle: -rotation).rotate(c)
    }

    private func click(_ location: CGPoint) {
        focused = true
        let layout = layout(level.rooms), camera = camera ?? fit(layout, size), p = camera.plan(location)
        let project = workspace.projectID
        if !workspace.placing, let w = layout.wall(at: p, tolerance: Double(8 / camera.scale)) {
            workspace.select(project: project, level: level.id, room: w.room)
            workspace.wallID = w.wall
        } else {
            let room = layout.room(at: p)
            workspace.select(project: project, level: level.id, room: room)
            workspace.wallID = nil
        }
        if !workspace.placing, NSApp.currentEvent?.clickCount == 2, workspace.roomID != nil { workspace.tab = .contour }
    }

    // MARK: Billentyűk, görgő

    private func nudge(_ press: KeyPress) -> KeyPress.Result {
        guard workspace.placing, let room = workspace.roomID else { return .ignored }
        let step = press.modifiers.contains(.option) ? 0.001 : press.modifiers.contains(.shift) ? 0.1 : 0.01
        let direction: Vec2 = switch press.key {
        case .leftArrow: Vec2(-1, 0)
        case .rightArrow: Vec2(1, 0)
        case .upArrow: Vec2(0, -1)
        default: Vec2(0, 1)
        }
        // A képernyőirányt vissza kell forgatni a tárolt koordinátákba.
        workspace.move(room: room, by: Rigid2(offset: Rigid2(angle: -rotation).rotate(direction * step)), name: "Szoba mozgatása")
        return .handled
    }

    /// Igaz, ha a terv felhasználta az eseményt.
    private func handle(_ event: NSEvent) -> Bool {
        guard let hover, event.window?.attachedSheet == nil, event.window?.isKeyWindow == true else { return false }
        if event.type == .magnify {
            zoom(by: 1 + event.magnification, around: hover)
        } else if !event.hasPreciseScrollingDeltas || event.modifierFlags.contains(.command) {
            // Egérgörgő: nagyítás a kurzor körül.
            let d = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.12)
            zoom(by: exp(max(-0.5, min(0.5, d))), around: hover)
        } else {
            var c = camera ?? fit(layout(level.rooms), size)
            c.origin.x += event.scrollingDeltaX; c.origin.y += event.scrollingDeltaY
            camera = c
        }
        return true
    }

    private func zoom(by factor: CGFloat, around a: CGPoint) {
        let base = fit(layout(level.rooms), size)
        var c = camera ?? base
        let scale = min(base.scale * 20, max(base.scale * 0.3, c.scale * factor)), k = scale / c.scale
        c.origin = CGPoint(x: a.x - (a.x - c.origin.x) * k, y: a.y - (a.y - c.origin.y) * k)
        c.scale = scale
        camera = c
    }
}
