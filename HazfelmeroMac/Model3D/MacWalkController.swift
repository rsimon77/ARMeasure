import AppKit
import Combine
import FloorPlanKit
import Observation
import RealityKit
import simd

/// A bejárás és a babaház vezérlése egérrel és billentyűzettel; az élethű és az alaprajzi modellhez is.
@MainActor @Observable
final class MacWalkController {
    enum Mode: String, CaseIterable { case walk = "Bejárás", doll = "Babaház" }
    enum Source {
        case textured(WalkContent)
        /// A javított alaprajzból felhúzott egyszerű modell.
        case plan(thickness: Double)
    }

    private(set) var mode = Mode.walk
    private(set) var loading: Double? = 0
    private(set) var failure: String?
    private(set) var labels: [WalkLabel] = []
    var eye: Float = 1.6
    var showObjects = false
    var focused = false
    private(set) var selected: Furniture?
    var furniture: [Furniture] { didSet { select(selected?.id) } }

    let source: Source
    let room: Room
    let bottoms: [UUID: Double]
    let names: [UUID: String]
    let geometry: WalkGeometry

    @ObservationIgnored let view = MacWalkView(frame: .zero)
    @ObservationIgnored private var scene: WalkScene?
    /// Az alaprajzi modell falai: babaházban a kamera felőliek eltűnnek.
    @ObservationIgnored private var walls: [(entity: Entity, point: SIMD2<Float>, out: SIMD2<Float>)] = []
    @ObservationIgnored private let camera = PerspectiveCamera()
    @ObservationIgnored private let highlight = Entity()
    @ObservationIgnored private let anchor = AnchorEntity(world: .zero)
    @ObservationIgnored private var updates: (any Cancellable)?

    @ObservationIgnored private(set) var position: SIMD2<Float> = .zero
    @ObservationIgnored private(set) var yaw: Float = 0
    @ObservationIgnored private(set) var pitch: Float = -0.17
    @ObservationIgnored private var velocity: SIMD2<Float> = .zero
    @ObservationIgnored private var target: SIMD2<Float>?
    @ObservationIgnored private var azimuth: Float = 0.6
    @ObservationIgnored private var elevation: Float = 0.95
    @ObservationIgnored private var distance: Float = 8

    init(source: Source, room: Room, bottoms: [UUID: Double], names: [UUID: String]) {
        self.source = source; self.room = room; self.bottoms = bottoms; self.names = names
        furniture = room.furniture
        if case .plan = source { geometry = WalkGeometry(room, scanned: false) } else { geometry = WalkGeometry(room) }
        view.environment.background = .color(NSColor(white: 0.08, alpha: 1))
        view.controller = self
        let start = geometry.start()
        position = start.position
        yaw = atan2(-start.direction.x, -start.direction.y)
        distance = max(4, simd_distance(geometry.low, geometry.high) * 1.5)
    }

    /// Újraépítéskor (pl. szerkesztés után) a nézőpont megmarad.
    func take(viewpointFrom old: MacWalkController) {
        if geometry.contains(old.position) { position = old.position; yaw = old.yaw; pitch = old.pitch }
        azimuth = old.azimuth; elevation = old.elevation; distance = old.distance; eye = old.eye
        mode = old.mode; showObjects = old.showObjects
    }

    func load() async {
        guard scene == nil else { return }
        do {
            let built: WalkScene
            switch source {
            case .textured(let content):
                let mesh = try await content.mesh()
                built = try await WalkScene.load(mesh, scale: Float(content.scale), height: Float(room.height)) { loading = $0 }
            case .plan(let thickness):
                built = try await plan(PlanMesh.room(room, thickness: thickness, bottoms: bottoms))
            }
            try Task.checkCancellation()
            scene = built
            for e in [built.shell, built.ceiling, highlight, camera] { anchor.addChild(e) }
            view.scene.addAnchor(anchor)
            updates = view.scene.subscribe(to: SceneEvents.Update.self) { [weak self] e in self?.tick(Float(e.deltaTime)) }
            loading = nil
            setMode(mode)
            select(selected?.id)
        } catch is CancellationError {
        } catch {
            failure = error.localizedDescription
        }
    }

    /// Megvilágítás nélkül, a lapok irányától függő árnyalattal: így a sarkok jól látszanak.
    private func plan(_ mesh: PlanMesh) async throws -> WalkScene {
        let scene = WalkScene()
        let colors: [PlanMesh.Kind: SIMD3<Double>] = [.floor: [0.55, 0.42, 0.30], .ceiling: [0.93, 0.93, 0.91], .wall: [0.86, 0.84, 0.80],
                                                      .glass: [0.55, 0.78, 0.95], .furniture: [0.38, 0.50, 0.64]]
        let light = simd_normalize(SIMD3<Float>(0.45, 0.8, 0.3))
        let shades = 6
        for solid in mesh.solids {
            var positions: [SIMD3<Float>] = [], faces: [UInt32] = []
            for t in 0..<solid.indices.count / 3 {
                for k in 0..<3 { positions.append(solid.positions[Int(solid.indices[3 * t + k])]) }
                let lit = (simd_dot(solid.normal(t), light) + 1) / 2
                faces.append(UInt32(max(0, min(shades - 1, Int(lit * Float(shades))))))
            }
            let base = colors[solid.kind] ?? [0.8, 0.8, 0.8]
            let materials = (0..<shades).map { i -> UnlitMaterial in
                let c = base * (0.55 + 0.45 * Double(i) / Double(shades - 1))
                var m = UnlitMaterial(applyPostProcessToneMap: false)
                m.color = .init(tint: NSColor(srgbRed: c.x, green: c.y, blue: c.z, alpha: 1))
                if solid.kind == .glass { m.blending = .transparent(opacity: 0.3) }
                return m
            }
            var d = MeshDescriptor()
            d.positions = MeshBuffer(positions)
            d.primitives = .triangles((0..<UInt32(positions.count)).map { $0 })
            d.materials = .perFace(faces)
            let entity = ModelEntity(mesh: try await MeshResource(from: [d]), materials: materials)
            (solid.kind == .ceiling ? scene.ceiling : scene.shell).addChild(entity)
            if let w = solid.wall { walls.append((entity, w.point, w.out)) }
        }
        return scene
    }

    func close() {
        updates?.cancel(); updates = nil
        view.held = []
        view.scene.anchors.removeAll()
    }

    func setMode(_ m: Mode) {
        mode = m; target = nil; velocity = .zero
        scene?.ceiling.isEnabled = m == .walk
        scene?.setCulling(m == .doll)
        if m == .walk { walls.forEach { $0.entity.isEnabled = true } }
        camera.camera.fieldOfViewInDegrees = m == .walk ? 68 : 40
    }

    // MARK: Bevitel

    func look(dx: CGFloat, dy: CGFloat) {
        if mode == .walk {
            turn(-Float(dx) * 0.005)
            pitch = max(-1.3, min(1.3, pitch - Float(dy) * 0.005))
        } else {
            azimuth -= Float(dx) * 0.008
            elevation = max(0.35, min(1.55, elevation + Float(dy) * 0.006))
        }
    }

    func turn(_ angle: Float) { yaw += angle }
    func step(forward: Float) { target = nil; position = geometry.move(position, by: heading * forward) }
    private var heading: SIMD2<Float> { SIMD2(-sin(yaw), -cos(yaw)) }

    func zoom(_ factor: CGFloat) {
        if mode == .doll { distance = max(2, min(30, distance / Float(factor))) }
    }

    /// Dupla kattintás: odasétál a padló megjelölt pontjához (babaházból le is ereszkedik).
    func move(to point: CGPoint) {
        guard let scene, let ray = view.ray(through: point), ray.direction.y < -0.03 else { return }
        let hit = ray.origin + ray.direction * ((scene.floorY - ray.origin.y) / ray.direction.y)
        var goal = SIMD2(hit.x, hit.z)
        if mode == .doll {
            guard geometry.contains(goal) else { return }
            position = geometry.move(goal, by: .zero)
            setMode(.walk)
            return
        }
        let d = goal - position, l = simd_length(d)
        guard l > 0.05 else { return }
        // A falig, nem azon túl.
        goal = position + d / l * min(l, geometry.ray(position, d / l) - WalkGeometry.radius - 0.02)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { position = goal } else { target = goal }
    }

    func select(_ id: UUID?) {
        selected = furniture.first { $0.id == id }
        highlight.children.removeAll()
        guard let f = selected, let scene else { return }
        for edge in WalkScene.outline(f, bottom: bottoms[f.id] ?? Double(scene.floorY)) { highlight.addChild(edge) }
    }

    func title(_ f: Furniture) -> String {
        // A képekből pontosított név csak addig érvényes, amíg a tárgyat kézzel át nem nevezik.
        if let n = names[f.id], ObjectNamer.map[f.name]?.values.contains(n) == true { return n }
        return f.name
    }

    // MARK: Képkockánként

    private func tick(_ dt: Float) {
        guard let scene, dt > 0 else { return }
        let dt = min(dt, 0.05)
        if view.window?.isKeyWindow == false { view.held = [] }
        let held = view.held
        func axis(_ plus: [MacWalkView.Key], _ minus: [MacWalkView.Key]) -> Float {
            (plus.contains(where: held.contains) ? 1 : 0) - (minus.contains(where: held.contains) ? 1 : 0)
        }
        if mode == .walk {
            let fast: Float = view.fast ? 2.2 : 1
            let forward = axis([.w, .up], [.s, .down]), side = axis([.d], [.a])
            turn(axis([.left], [.right]) * 1.6 * fast * dt)
            let height = axis([.e], [.q])
            if height != 0 { eye = max(0.8, min(2.2, eye + height * 0.6 * dt)) }
            var wanted: SIMD2<Float> = .zero
            if forward != 0 || side != 0 {
                let right = SIMD2(cos(yaw), -sin(yaw))
                wanted = simd_normalize(heading * forward + right * side) * 1.3 * fast
                target = nil
            }
            if let t = target {
                let d = t - position, l = simd_length(d)
                if l < 0.03 { target = nil } else { wanted = d / l * min(1.6, l * 2.5) }
            }
            // Lágy gyorsítás és lassítás.
            velocity += (wanted - velocity) * (1 - exp(-dt / 0.12))
            if simd_length(velocity) > 0.005 { position = geometry.move(position, by: velocity * dt) }
            camera.position = SIMD3(position.x, scene.floorY + eye, position.y)
            camera.orientation = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: pitch, axis: SIMD3(1, 0, 0))
        } else {
            azimuth += axis([.d, .right], [.a, .left]) * 1.5 * dt
            elevation = max(0.35, min(1.55, elevation + axis([.w, .up], [.s, .down]) * dt))
            let c = SIMD3(geometry.center.x, scene.floorY + 0.6, geometry.center.y)
            let offset = SIMD3(cos(elevation) * sin(azimuth), sin(elevation), cos(elevation) * cos(azimuth)) * distance
            camera.position = c + offset
            camera.orientation = simd_quatf(angle: azimuth, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: -elevation, axis: SIMD3(1, 0, 0))
            for w in walls {
                w.entity.isEnabled = simd_dot(SIMD2(camera.position.x, camera.position.z) - w.point, w.out) <= 0
            }
        }
        updateLabels(scene.floorY)
    }

    private func updateLabels(_ floor: Float) {
        var next: [WalkLabel] = []
        if showObjects {
            let forward = camera.orientation.act(SIMD3(0, 0, -1))
            for f in furniture {
                let bottom = bottoms[f.id].map { Float($0) } ?? floor
                let p = SIMD3(Float(f.center.x), bottom + Float(f.height) + 0.08, Float(f.center.y))
                let d = p - camera.position
                guard simd_dot(d, forward) > 0.2, mode == .doll || simd_length(d) < 7, var point = view.project(p) else { continue }
                // Az AppKit nézet y tengelye felfelé nő, a SwiftUI rétegé lefelé.
                if !view.isFlipped { point.y = view.bounds.height - point.y }
                guard view.bounds.insetBy(dx: 10, dy: 20).contains(point) else { continue }
                next.append(WalkLabel(id: f.id, text: title(f), point: CGPoint(x: point.x.rounded(), y: point.y.rounded())))
            }
        }
        if next != labels { labels = next }
    }
}

/// Egér és billentyűk. A billentyűk csak fókuszban hatnak.
final class MacWalkView: ARView {
    enum Key: UInt16 { case a = 0, s = 1, d = 2, q = 12, w = 13, e = 14, left = 123, right = 124, down = 125, up = 126 }
    weak var controller: MacWalkController?
    var held: Set<Key> = []
    private(set) var fast = false

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func becomeFirstResponder() -> Bool { controller?.focused = true; return true }
    override func resignFirstResponder() -> Bool { held = []; fast = false; controller?.focused = false; return true }

    override func keyDown(with event: NSEvent) {
        fast = event.modifierFlags.contains(.shift)
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return super.keyDown(with: event) }
        if let key = Key(rawValue: event.keyCode) { held.insert(key) }
        else if event.keyCode == 53 { window?.makeFirstResponder(nil) }
        else { super.keyDown(with: event) }
    }
    override func keyUp(with event: NSEvent) {
        if let key = Key(rawValue: event.keyCode) { held.remove(key) } else { super.keyUp(with: event) }
    }
    override func flagsChanged(with event: NSEvent) { fast = event.modifierFlags.contains(.shift); super.flagsChanged(with: event) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.clickCount == 2 {
            var p = convert(event.locationInWindow, from: nil)
            if isFlipped { p.y = bounds.height - p.y }
            controller?.move(to: p)
        }
    }
    override func mouseDragged(with event: NSEvent) { controller?.look(dx: event.deltaX, dy: event.deltaY) }
    override func scrollWheel(with event: NSEvent) {
        let dy = Float(event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 0.01 : 0.2)
        if controller?.mode == .walk { controller?.step(forward: max(-0.5, min(0.5, dy))) }
        else { controller?.zoom(CGFloat(exp(dy * 0.5))) }
    }
    override func magnify(with event: NSEvent) {
        if controller?.mode == .walk { controller?.step(forward: Float(event.magnification) * 2) }
        else { controller?.zoom(1 + event.magnification) }
    }
}
