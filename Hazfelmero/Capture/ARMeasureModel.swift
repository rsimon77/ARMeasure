import ARKit
import FloorPlanKit
import Observation
import SceneKit

/// Egy rögzítés eredménye: illesztett sík és a célkereszt alatti pont.
struct PatchCapture: Sendable {
    var plane: Plane
    var point: Vec3
}

enum PatchError: LocalizedError {
    case noPlane, grazing, edge
    var errorDescription: String? {
        switch self {
        case .noPlane: "Nem találok egyenletes felületet. Célozz sima falrészre, ne élre vagy tárgyra."
        case .grazing: "Túl lapos a rálátás. Állj inkább szembe a felülettel."
        case .edge: "A célkereszt élen vagy mélységugráson van. Célozz kicsit beljebb a felületre."
        }
    }
}

enum PatchSolver {
    static func solve(points: [Vec3], rays: [(origin: Vec3, direction: Vec3)], depths: [Vec3]) throws -> PatchCapture {
        guard let plane = PlaneFit.fit(points) else { throw PatchError.noPlane }
        let hits = try rays.map { ray -> Vec3 in
            let d = FloorPlanKit.normalized(ray.direction), c = FloorPlanKit.dot(d, plane.normal)
            guard abs(c) > 0.25 else { throw PatchError.grazing }
            return ray.origin + d * (FloorPlanKit.dot(plane.center - ray.origin, plane.normal) / c)
        }
        func mid(_ v: [Vec3]) -> Vec3 {
            let s = [v.map(\.x), v.map(\.y), v.map(\.z)].map { $0.sorted()[$0.count / 2] }
            return Vec3(s[0], s[1], s[2])
        }
        let point = mid(hits)
        if !depths.isEmpty, FloorPlanKit.length(mid(depths) - point) > 0.04 { throw PatchError.edge }
        return PatchCapture(plane: plane, point: point)
    }
}

@MainActor @Observable
final class ARMeasureModel {
    var mode = ARMeasureMode.planes { didSet { if mode != oldValue { reset() } } }
    private(set) var captures: [PatchCapture] = []
    /// Nyers (kalibráció nélküli) távolság és bizonytalanság, méterben.
    private(set) var result: (distance: Double, sigma: Double)?
    private(set) var progress: Double?
    private(set) var message: String?

    @ObservationIgnored private(set) lazy var view = ARSCNView()
    @ObservationIgnored private let markers = SCNNode()
    @ObservationIgnored private var task: Task<Void, Never>?

    private static let frameTarget = 40

    func start() {
        let config = ARWorldTrackingConfiguration()
        config.frameSemantics = .sceneDepth
        view.scene.rootNode.addChildNode(markers)
        view.session.run(config, options: [.resetTracking])
        reset()
    }

    func stop() {
        task?.cancel()
        view.session.pause()
    }

    func reset() {
        task?.cancel()
        captures = []; result = nil; progress = nil; message = nil
        markers.childNodes.forEach { $0.removeFromParentNode() }
    }

    func capture() {
        guard progress == nil, result == nil else { return }
        message = nil; progress = 0
        task = Task { await gather(mode) }
    }

    private func gather(_ mode: ARMeasureMode) async {
        let half = mode == .planes ? 25 : 6, step = mode == .planes ? 2 : 1
        var points: [Vec3] = [], depths: [Vec3] = []
        var rays: [(origin: Vec3, direction: Vec3)] = []
        var startPose: simd_float4x4?
        var last: TimeInterval = 0
        let deadline = Date().addingTimeInterval(4)
        func abort(_ text: String) { progress = nil; message = text }

        while rays.count < Self.frameTarget, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(25))
            if Task.isCancelled { return }
            guard let frame = view.session.currentFrame, frame.timestamp != last else { continue }
            last = frame.timestamp
            guard case .normal = frame.camera.trackingState else { return abort("Gyenge a követés. Mozgasd kicsit a telefont, majd próbáld újra.") }
            let pose = frame.camera.transform
            if let startPose {
                let d = poseDelta(startPose, pose)
                if d.distance > 0.03 || d.degrees > 2 { return abort("Megmozdult a telefon. Tartsd mozdulatlanul, és rögzítsd újra.") }
            } else {
                startPose = pose
            }
            guard let s = DepthSnapshot(frame) else { continue }
            let cu = s.width / 2, cv = s.height / 2
            var added = 0
            for v in stride(from: cv - half, to: cv + half, by: step) {
                for u in stride(from: cu - half, to: cu + half, by: step) {
                    guard let d = s.depth(u, v, in: 0.25...5) else { continue }
                    points.append(pose.point(s.projector.cameraPoint(u: Float(u), v: Float(v), depth: d)))
                    added += 1
                }
            }
            guard added > 0 else { continue }
            let mu = Float(s.width) / 2 - 0.5, mv = Float(s.height) / 2 - 0.5
            rays.append((pose.point(.zero), pose.direction(s.projector.cameraPoint(u: mu, v: mv, depth: 1))))
            if let d = s.depth(cu, cv, in: 0.25...5) {
                depths.append(pose.point(s.projector.cameraPoint(u: Float(cu), v: Float(cv), depth: d)))
            }
            progress = Double(rays.count) / Double(Self.frameTarget)
        }
        guard rays.count >= 25, points.count >= (mode == .planes ? 6000 : 1500) else {
            return abort("Kevés a megbízható mélységpont. Menj közelebb (0,5–3 m), és kerüld a tükröt, üveget, fekete felületet.")
        }
        do {
            let (p, r, d) = (points, rays, depths)
            let capture = try await Task.detached { try PatchSolver.solve(points: p, rays: r, depths: d) }.value
            if Task.isCancelled { return }
            progress = nil
            add(capture)
        } catch {
            if !Task.isCancelled { abort(error.localizedDescription) }
        }
    }

    private func add(_ capture: PatchCapture) {
        guard let first = captures.first else {
            captures = [capture]
            marker(capture.point)
            return
        }
        let distance: Double, end: Vec3
        if mode == .planes {
            guard let d = PlaneFit.distance(first.plane, capture.plane) else {
                message = "A két fal nem párhuzamos. Rögzítsd újra a második felületet."
                return
            }
            guard d > 0.05 else {
                message = "Ugyanazt a felületet rögzítetted kétszer. Célozz a szemközti falra."
                return
            }
            distance = d
            // A vonal az első ponttól a második sík felé, merőlegesen.
            let n = first.plane.normal, side: Double = FloorPlanKit.dot(capture.plane.center - first.point, n) < 0 ? -1 : 1
            end = first.point + n * (side * d)
        } else {
            distance = FloorPlanKit.length(capture.point - first.point)
            end = capture.point
        }
        captures.append(capture)
        marker(capture.point)
        line(first.point, end)
        // Óvatos becslés: a LiDAR hibája képkockák között korrelált, ezért nem átlagolódik ki.
        let base = mode == .planes ? 0.004 : 0.008
        let parts = [first.plane.rms, capture.plane.rms, base, 0.002 * distance]
        result = (distance, parts.reduce(0) { $0 + $1 * $1 }.squareRoot())
    }

    private func marker(_ p: Vec3) {
        let sphere = SCNSphere(radius: 0.01)
        sphere.firstMaterial = material()
        let node = SCNNode(geometry: sphere)
        node.simdPosition = SIMD3<Float>(p)
        markers.addChildNode(node)
    }

    private func line(_ a: Vec3, _ b: Vec3) {
        let v = SIMD3<Float>(b - a), l = simd_length(v)
        guard l > 0.001 else { return }
        let cylinder = SCNCylinder(radius: 0.003, height: CGFloat(l))
        cylinder.firstMaterial = material()
        let node = SCNNode(geometry: cylinder)
        node.simdPosition = SIMD3<Float>((a + b) / 2)
        node.simdOrientation = simd_quatf(from: SIMD3(0, 1, 0), to: v / l)
        markers.addChildNode(node)
    }

    private func material() -> SCNMaterial {
        let m = SCNMaterial()
        m.diffuse.contents = UIColor.systemYellow
        m.lightingModel = .constant
        m.readsFromDepthBuffer = false
        return m
    }
}
