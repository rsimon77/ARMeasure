import Combine
import CoreMotion
import FloorPlanKit
import simd
import Observation
import RealityKit
import UIKit

@MainActor @Observable
final class WalkController {
    enum Mode: String, CaseIterable { case walk = "Bejárás", doll = "Babaház" }

    private(set) var mode = Mode.walk
    private(set) var loading: Double? = 0
    private(set) var failure: String?
    private(set) var labels: [WalkLabel] = []
    /// A botkormány középpontja és kitérése (−1…1), amíg az ujj rajta van.
    var stick: (center: CGPoint, value: CGVector)?
    var eye: Float = 1.6
    var showObjects = false
    private(set) var selected: Furniture?
    private(set) var gyro = false
    var furniture: [Furniture]
    var names: [UUID: String]
    let content: WalkContent
    let geometry: WalkGeometry

    @ObservationIgnored let view: WalkARView
    @ObservationIgnored private var scene: WalkScene?
    @ObservationIgnored private let camera = PerspectiveCamera()
    @ObservationIgnored private let highlight = Entity()
    @ObservationIgnored private let anchor = AnchorEntity(world: .zero)
    @ObservationIgnored private var updates: (any Cancellable)?
    @ObservationIgnored private let motion = CMMotionManager()
    @ObservationIgnored private var lastAttitude: (yaw: Float, pitch: Float)?

    @ObservationIgnored var position: SIMD2<Float> = .zero
    @ObservationIgnored var yaw: Float = 0
    @ObservationIgnored var pitch: Float = -0.17
    @ObservationIgnored private var velocity: SIMD2<Float> = .zero
    @ObservationIgnored private var target: SIMD2<Float>?
    @ObservationIgnored private var azimuth: Float = 0.6
    @ObservationIgnored private var elevation: Float = 0.95
    @ObservationIgnored private var distance: Float = 8

    init(_ content: WalkContent) {
        self.content = content
        geometry = WalkGeometry(content.room)
        furniture = content.room.furniture
        names = content.names
        view = WalkARView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
        view.renderOptions = [.disableMotionBlur, .disableDepthOfField, .disableHDR, .disableCameraGrain,
                              .disableGroundingShadows, .disableAREnvironmentLighting, .disablePersonOcclusion, .disableFaceMesh]
        view.environment.background = .color(UIColor(white: 0.08, alpha: 1))
        view.controller = self
        view.installGestures()
        let start = geometry.start()
        position = start.position
        yaw = atan2(-start.direction.x, -start.direction.y)
        distance = max(5, simd_distance(geometry.low, geometry.high) * 1.9)
    }

    func load() async {
        guard scene == nil else { return }
        do {
            let mesh = try await content.mesh()
            let built = try await WalkScene.load(mesh, scale: Float(content.scale), height: Float(content.room.height)) { loading = $0 }
            scene = built
            camera.camera.fieldOfViewInDegrees = 88
            for e in [built.shell, built.ceiling, highlight, camera] { anchor.addChild(e) }
            view.scene.addAnchor(anchor)
            updates = view.scene.subscribe(to: SceneEvents.Update.self) { [weak self] e in self?.tick(Float(e.deltaTime)) }
            loading = nil
            setMode(mode)
        } catch is CancellationError {
        } catch {
            failure = error.localizedDescription
        }
    }

    func close() {
        updates?.cancel(); updates = nil
        motion.stopDeviceMotionUpdates()
        view.scene.anchors.removeAll()
    }

    func setMode(_ m: Mode) {
        mode = m; target = nil; velocity = .zero; stick = nil
        scene?.ceiling.isEnabled = m == .walk
        scene?.setCulling(m == .doll)
        camera.camera.fieldOfViewInDegrees = m == .walk ? 88 : 50
        if m == .doll { setGyro(false) }
    }

    func setGyro(_ on: Bool) {
        gyro = on && motion.isDeviceMotionAvailable
        lastAttitude = nil
        if gyro { motion.deviceMotionUpdateInterval = 1 / 60; motion.startDeviceMotionUpdates(using: .xArbitraryZVertical) }
        else { motion.stopDeviceMotionUpdates() }
    }

    // MARK: Bevitel

    func look(dx: CGFloat, dy: CGFloat) {
        if mode == .walk {
            yaw -= Float(dx) * 0.005
            pitch = max(-1.3, min(1.3, pitch - Float(dy) * 0.005))
        } else {
            azimuth -= Float(dx) * 0.008
            elevation = max(0.35, min(1.55, elevation + Float(dy) * 0.006))
        }
    }

    func pinch(_ factor: CGFloat) {
        if mode == .doll { distance = max(2, min(30, distance / Float(factor))) }
    }

    /// Dupla koppintás: odasétál a padló megjelölt pontjához (babaházból le is ereszkedik).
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
        if UIAccessibility.isReduceMotionEnabled {
            UIView.transition(with: view, duration: 0.25, options: .transitionCrossDissolve) { self.position = goal }
        } else {
            target = goal
        }
    }

    /// VoiceOver-lépések.
    func step(forward: Float) { position = geometry.move(position, by: heading * forward) }
    func turn(_ angle: Float) { yaw += angle }
    private var heading: SIMD2<Float> { SIMD2(-sin(yaw), -cos(yaw)) }

    func select(_ id: UUID?) {
        selected = furniture.first { $0.id == id }
        highlight.children.removeAll()
        guard let f = selected, let scene else { return }
        for edge in WalkScene.outline(f, bottom: content.bottoms[f.id] ?? Double(scene.floorY)) { highlight.addChild(edge) }
    }

    func title(_ f: Furniture) -> String { names[f.id] ?? f.name }

    func rename(_ id: UUID, to name: String) {
        guard let i = furniture.firstIndex(where: { $0.id == id }) else { return }
        furniture[i].name = name; names[id] = nil
        content.rename?(id, name)
        selected = furniture[i]
    }

    // MARK: Képkockánként

    private func tick(_ dt: Float) {
        guard let scene, dt > 0 else { return }
        let dt = min(dt, 0.05)
        if mode == .walk {
            if gyro, let m = motion.deviceMotion {
                let q = m.attitude.quaternion
                let f = simd_quatf(ix: Float(q.x), iy: Float(q.y), iz: Float(q.z), r: Float(q.w)).act(SIMD3(0, 0, -1))
                let now = (yaw: atan2(f.y, f.x), pitch: asin(max(-1, min(1, f.z))))
                if let last = lastAttitude {
                    var d = now.yaw - last.yaw
                    if d > .pi { d -= 2 * .pi } else if d < -.pi { d += 2 * .pi }
                    yaw += d; pitch = max(-1.3, min(1.3, pitch + now.pitch - last.pitch))
                }
                lastAttitude = now
            }
            let speed: Float = UIAccessibility.isReduceMotionEnabled ? 0.8 : 1.3
            var wanted: SIMD2<Float> = .zero
            if let s = stick?.value {
                let right = SIMD2(cos(yaw), -sin(yaw))
                wanted = (heading * Float(-s.dy) + right * Float(s.dx)) * speed
                if s != .zero { target = nil }
            }
            if let t = target {
                let d = t - position, l = simd_length(d)
                if l < 0.03 { target = nil } else { wanted = d / l * min(speed * 1.2, l * 2.5) }
            }
            // Lágy gyorsítás és lassítás.
            velocity += (wanted - velocity) * (1 - exp(-dt / 0.16))
            if simd_length(velocity) > 0.005 { position = geometry.move(position, by: velocity * dt) }
            camera.position = SIMD3(position.x, scene.floorY + eye, position.y)
            camera.orientation = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: pitch, axis: SIMD3(1, 0, 0))
        } else {
            let c = SIMD3(geometry.center.x, scene.floorY + 0.6, geometry.center.y)
            let offset = SIMD3(cos(elevation) * sin(azimuth), sin(elevation), cos(elevation) * cos(azimuth)) * distance
            camera.position = c + offset
            camera.orientation = simd_quatf(angle: azimuth, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: -elevation, axis: SIMD3(1, 0, 0))
        }
        updateLabels(scene.floorY)
    }

    private func updateLabels(_ floor: Float) {
        var next: [WalkLabel] = []
        if showObjects {
            let forward = camera.orientation.act(SIMD3(0, 0, -1))
            for f in furniture {
                let bottom = content.bottoms[f.id].map { Float($0) } ?? floor
                let p = SIMD3(Float(f.center.x), bottom + Float(f.height) + 0.08, Float(f.center.y))
                let d = p - camera.position
                guard simd_dot(d, forward) > 0.2, mode == .doll || simd_length(d) < 7,
                      let point = view.project(p), view.bounds.insetBy(dx: 10, dy: 60).contains(point) else { continue }
                next.append(WalkLabel(id: f.id, text: title(f), point: CGPoint(x: point.x.rounded(), y: point.y.rounded())))
            }
        }
        if next != labels { labels = next }
    }
}

/// Érintések: bal alul botkormány, máshol nézelődés; két ujjal nagyítás, dupla koppintás.
final class WalkARView: ARView {
    weak var controller: WalkController?
    private var stickTouch: UITouch?
    private var lookTouches: [UITouch] = []
    private var installed = false

    func installGestures() {
        guard !installed else { return }
        installed = true
        isMultipleTouchEnabled = true
        isAccessibilityElement = false
        let tap = UITapGestureRecognizer(target: self, action: #selector(doubleTap))
        tap.numberOfTapsRequired = 2
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        for g in [tap, pinch] { g.cancelsTouchesInView = false; g.delaysTouchesEnded = false; addGestureRecognizer(g) }
    }

    @objc private func doubleTap(_ g: UITapGestureRecognizer) {
        let p = g.location(in: self)
        if !inStickArea(p) { controller?.move(to: p) }
    }
    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        controller?.pinch(g.scale)
        g.scale = 1
    }

    private func inStickArea(_ p: CGPoint) -> Bool {
        controller?.mode == .walk && p.x < bounds.width * 0.45 && p.y > bounds.height * 0.62
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            let p = t.location(in: self)
            if stickTouch == nil, inStickArea(p) { stickTouch = t; controller?.stick = (p, .zero) }
            else { lookTouches.append(t) }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            let p = t.location(in: self)
            if t == stickTouch, let c = controller?.stick?.center {
                var dx = (p.x - c.x) / 55, dy = (p.y - c.y) / 55
                let l = hypot(dx, dy)
                if l > 1 { dx /= l; dy /= l }
                controller?.stick?.value = CGVector(dx: dx, dy: dy)
            } else if t == lookTouches.first, lookTouches.count == 1 || controller?.mode == .walk {
                let q = t.previousLocation(in: self)
                controller?.look(dx: p.x - q.x, dy: p.y - q.y)
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { release(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { release(touches) }

    private func release(_ touches: Set<UITouch>) {
        if let t = stickTouch, touches.contains(t) { stickTouch = nil; controller?.stick = nil }
        lookTouches.removeAll { touches.contains($0) }
    }
}
