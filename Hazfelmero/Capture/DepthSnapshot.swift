import ARKit
import FloorPlanKit

/// Egy képkocka mélységadatának másolata, hogy az ARFrame-et ne kelljen megtartani.
struct DepthSnapshot: Sendable {
    let width: Int, height: Int
    let depth: [Float]
    let confidence: [UInt8]
    let projector: DepthProjector
    let transform: simd_float4x4

    init?(_ frame: ARFrame) {
        guard let data = frame.sceneDepth, let conf = data.confidenceMap else { return nil }
        let w = CVPixelBufferGetWidth(data.depthMap), h = CVPixelBufferGetHeight(data.depthMap)
        guard CVPixelBufferGetWidth(conf) == w, CVPixelBufferGetHeight(conf) == h,
              let d: [Float] = Self.copy(data.depthMap, zero: 0), let c: [UInt8] = Self.copy(conf, zero: 0) else { return nil }
        width = w; height = h; depth = d; confidence = c
        transform = frame.camera.transform
        let res = frame.camera.imageResolution
        projector = DepthProjector(intrinsics: frame.camera.intrinsics, imageSize: SIMD2(Float(res.width), Float(res.height)),
                                   depthSize: SIMD2(Float(w), Float(h)))
    }

    private static func copy<T>(_ buffer: CVPixelBuffer, zero: T) -> [T]? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer), row = CVPixelBufferGetBytesPerRow(buffer)
        var out = [T](repeating: zero, count: w * h)
        out.withUnsafeMutableBytes { dst in
            let line = w * MemoryLayout<T>.stride
            for y in 0..<h { memcpy(dst.baseAddress! + y * line, base + y * row, line) }
        }
        return out
    }

    /// Csak a nagy megbízhatóságú, a tartományba eső mélység.
    func depth(_ u: Int, _ v: Int, in range: ClosedRange<Float>) -> Float? {
        guard u >= 0, v >= 0, u < width, v < height else { return nil }
        let i = v * width + u
        guard confidence[i] >= UInt8(ARConfidenceLevel.high.rawValue), range.contains(depth[i]) else { return nil }
        return depth[i]
    }

    /// Felületi pontok normálissal a pontfelhőhöz; mélységugrásnál és súroló rálátásnál kihagyja a pontot.
    func addSurfacePoints(to cloud: inout PointCloud) {
        let range: ClosedRange<Float> = 0.4...3.5, k = 2
        for v in stride(from: k, to: height - k, by: 2) {
            for u in stride(from: k, to: width - k, by: 2) {
                guard let d = depth(u, v, in: range),
                      let l = depth(u - k, v, in: range), let r = depth(u + k, v, in: range),
                      let t = depth(u, v - k, in: range), let b = depth(u, v + k, in: range) else { continue }
                // Sík felületen a két oldali különbség közel egyforma; ugrásnál (élnél) nem.
                let bend = max(0.015, 0.01 * d), jump = max(0.04, 0.05 * d)
                guard abs(l + r - 2 * d) < bend, abs(t + b - 2 * d) < bend,
                      abs(r - l) < 2 * jump, abs(b - t) < 2 * jump else { continue }
                let p = projector.cameraPoint(u: Float(u), v: Float(v), depth: d)
                let du = projector.cameraPoint(u: Float(u + k), v: Float(v), depth: r)
                    - projector.cameraPoint(u: Float(u - k), v: Float(v), depth: l)
                let dv = projector.cameraPoint(u: Float(u), v: Float(v + k), depth: b)
                    - projector.cameraPoint(u: Float(u), v: Float(v - k), depth: t)
                var n = simd_normalize(simd_cross(du, dv))
                let view = simd_normalize(-p)
                if simd_dot(n, view) < 0 { n = -n }
                // Közelről ferdébb rálátást is elfogadunk (kb. 75°), hogy a keskeny élek, fülkeoldalak ne vesszenek el.
                guard simd_dot(n, view) >= (d < 2 ? 0.26 : 0.35) else { continue }
                cloud.add(transform.point(p), normal: transform.direction(n))
            }
        }
    }
}
