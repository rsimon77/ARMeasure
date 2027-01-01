import ARKit
import FloorPlanKit
import Observation

private actor CloudAccumulator {
    private(set) var cloud = PointCloud()
    func add(_ s: DepthSnapshot) -> Int { s.addSurfacePoints(to: &cloud); return cloud.sampleCount }
    func reset() { cloud = PointCloud() }
}

/// Másodpercenként kb. 6-szor mintát vesz a futó ARSession mélységképéből.
/// Az ARSession delegate-et szándékosan nem veszi el: azt a RoomCaptureView használja.
@MainActor @Observable
final class DepthSampler {
    private(set) var sampleCount = 0
    @ObservationIgnored private let accumulator = CloudAccumulator()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var busy = false
    @ObservationIgnored private var last: (time: TimeInterval, transform: simd_float4x4)?
    @ObservationIgnored private var missingDepth = 0

    func start(session: ARSession) {
        stop()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick(session)
                try? await Task.sleep(for: .milliseconds(160))
            }
        }
    }

    func stop() { loop?.cancel(); loop = nil; last = nil; missingDepth = 0 }

    func reset() async {
        stop()
        await accumulator.reset()
        sampleCount = 0
    }

    func cloud() async -> PointCloud { await accumulator.cloud }

    private func tick(_ session: ARSession) {
        guard let frame = session.currentFrame, frame.timestamp != last?.time else { return }
        let pose = frame.camera.transform
        defer { last = (frame.timestamp, pose) }
        guard case .normal = frame.camera.trackingState else { return }
        if frame.sceneDepth == nil { requestDepth(session); return }
        guard let prev = last else { return }
        let dt = Float(frame.timestamp - prev.time), delta = poseDelta(prev.transform, pose)
        guard dt > 0, delta.distance / dt < 0.6, delta.degrees / dt < 60, !busy, let snapshot = DepthSnapshot(frame) else { return }
        busy = true
        Task {
            let n = await accumulator.add(snapshot)
            if loop != nil { sampleCount = n }
            busy = false
        }
    }

    /// Ha a RoomPlan konfigurációja nem kér mélységképet, egyszer hozzáadjuk (a követés nem indul újra).
    private func requestDepth(_ session: ARSession) {
        missingDepth += 1
        guard missingDepth == 8, let config = session.configuration as? ARWorldTrackingConfiguration,
              ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) else { return }
        config.frameSemantics.insert(.sceneDepth)
        session.run(config)
    }
}
