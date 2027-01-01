import FloorPlanKit
import simd

/// Mélységképpont → térbeli pont (tiszta, ARKit nélkül is tesztelhető számítás).
struct DepthProjector: Sendable {
    var fx: Float, fy: Float, cx: Float, cy: Float

    /// A kameramátrix a teljes képre vonatkozik; itt átskálázzuk a mélységtérkép méretére.
    init(intrinsics: simd_float3x3, imageSize: SIMD2<Float>, depthSize: SIMD2<Float>) {
        let s = depthSize / imageSize
        fx = intrinsics[0][0] * s.x; fy = intrinsics[1][1] * s.y
        cx = intrinsics[2][0] * s.x; cy = intrinsics[2][1] * s.y
    }

    /// Kamerakoordináta (x jobbra, y fel, z hátra); `u`, `v` a képpont indexe, a számítás a közepére vonatkozik.
    func cameraPoint(u: Float, v: Float, depth: Float) -> SIMD3<Float> {
        SIMD3((u + 0.5 - cx) / fx * depth, -(v + 0.5 - cy) / fy * depth, -depth)
    }
}

extension simd_float4x4 {
    func point(_ p: SIMD3<Float>) -> Vec3 {
        let q = self * SIMD4(p, 1)
        return Vec3(Double(q.x), Double(q.y), Double(q.z))
    }
    func direction(_ d: SIMD3<Float>) -> Vec3 {
        let q = self * SIMD4(d, 0)
        return Vec3(Double(q.x), Double(q.y), Double(q.z))
    }
    var position: SIMD3<Float> { SIMD3(columns.3.x, columns.3.y, columns.3.z) }
}

/// Elmozdulás két kameraállás között: méter és fok.
func poseDelta(_ a: simd_float4x4, _ b: simd_float4x4) -> (distance: Float, degrees: Float) {
    let q = simd_quatf(a).inverse * simd_quatf(b)
    let angle = 2 * acos(min(1, abs(q.real)))
    return (simd_distance(a.position, b.position), angle * 180 / .pi)
}
