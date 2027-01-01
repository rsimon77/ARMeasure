import FloorPlanKit
import ImageIO
import Vision
import simd

/// A RoomPlan durva kategóriáinak pontosítása Vision-képosztályozással, a legjobb rálátású képkivágásokon.
enum ObjectNamer {
    /// RoomPlan-név → (Vision-címke → magyar név). Más kategóriába a pontosítás nem léphet át.
    static let map: [String: [String: String]] = [
        "Szék": ["swivel_chair": "Irodai szék", "armchair": "Fotel", "stool": "Ülőke", "high_chair": "Etetőszék",
                 "folding_chair": "Összecsukható szék", "bench": "Pad", "wheelchair": "Kerekesszék"],
        "Asztal": ["desk": "Íróasztal"],
        "Szekrény": ["bookshelf": "Könyvespolc", "closet": "Gardróbszekrény"],
        "Kanapé": ["armchair": "Fotel", "chaise": "Heverő"],
        "Ágy": ["crib": "Kiságy"],
        "Mosdó/mosogató": ["kitchen_sink": "Mosogató", "washbasin": "Mosdó"],
        "Televízió": ["computer_monitor": "Monitor"],
        "Sütő": ["microwave": "Mikrohullámú sütő"],
        "Tárgy": ["piano": "Zongora", "treadmill": "Futópad", "fishtank": "Akvárium", "printer": "Nyomtató",
                  "electric_fan": "Ventilátor", "suitcase": "Bőrönd", "bicycle": "Kerékpár", "stroller": "Babakocsi"],
    ]
    private static let threshold: Float = 0.55

    /// A doboz nyolc sarka (szoba-koordináták, y felfelé).
    static func corners(_ f: Furniture, bottom: Double) -> [SIMD3<Float>] {
        let c = SIMD3(Float(f.center.x), Float(bottom), Float(f.center.y))
        let x = SIMD3(Float(cos(f.angle)), 0, Float(sin(f.angle))) * Float(f.size.x / 2)
        let z = SIMD3(Float(-sin(f.angle)), 0, Float(cos(f.angle))) * Float(f.size.y / 2)
        return (0..<8).map { i in c + x * (i & 1 == 0 ? -1 : 1) + z * (i & 2 == 0 ? -1 : 1) + SIMD3(0, i & 4 == 0 ? 0 : Float(f.height), 0) }
    }

    static func names(_ furniture: [Furniture], bottoms: [UUID: Double], floor: Float, frames: [Keyframe],
                      folder: URL, scale k: Double) async -> [UUID: String] {
        var out: [UUID: String] = [:]
        for f in furniture {
            guard let labels = map[f.name], !Task.isCancelled else { continue }
            let box = corners(f, bottom: bottoms[f.id] ?? Double(floor)).map { $0 / Float(k) }
            let views = frames.compactMap { view(of: box, in: $0, folder: folder) }.sorted { $0.score > $1.score }.prefix(3)
            var sums: [String: Float] = [:]
            var used = 0
            for v in views {
                guard let image = load(folder.appending(path: v.frame.image))?.cropping(to: v.crop),
                      let result = try? await ClassifyImageRequest().perform(on: image, orientation: orientation(v.frame.camera)) else { continue }
                used += 1
                for o in result where labels[o.identifier] != nil { sums[o.identifier, default: 0] += o.confidence }
            }
            if used > 0, let best = sums.max(by: { $0.value < $1.value }), best.value / Float(used) >= threshold {
                out[f.id] = labels[best.key]
            }
        }
        return out
    }

    private static func view(of box: [SIMD3<Float>], in frame: Keyframe, folder: URL) -> (frame: Keyframe, crop: CGRect, score: Float)? {
        let cam = frame.camera, inverse = cam.transform.inverse
        func project(_ p: SIMD3<Float>) -> (point: CGPoint, depth: Float)? {
            let q = inverse * SIMD4(p, 1)
            guard q.z < -0.2 else { return nil }
            return (CGPoint(x: Double(cam.cx + cam.fx * q.x / -q.z), y: Double(cam.cy - cam.fy * q.y / -q.z)), -q.z)
        }
        let points = box.compactMap(project)
        guard points.count == 8, let first = points.first else { return nil }
        let full = points.dropFirst().reduce(CGRect(origin: first.point, size: .zero)) { $0.union(CGRect(origin: $1.point, size: .zero)) }
        let image = CGRect(x: 0, y: 0, width: cam.width, height: cam.height)
        let seen = full.intersection(image)
        guard !seen.isNull, seen.width > 160, seen.height > 160 else { return nil }
        let visible = Float(seen.width * seen.height / max(1, full.width * full.height))
        guard visible > 0.6 else { return nil }
        var score = visible * min(0.5, Float(seen.width * seen.height / (image.width * image.height)))
        // Takarás: ha a közép irányában jóval közelebbi felület van, ez a kép gyengébb.
        let center = box.reduce(.zero, +) / 8
        if let p = project(center), image.contains(p.point),
           let d = (try? Data(contentsOf: folder.appending(path: frame.depth))).flatMap(DepthImage.init(data:)) {
            let u = min(d.width - 1, Int(p.point.x / image.width * Double(d.width)))
            let v = min(d.height - 1, Int(p.point.y / image.height * Double(d.height)))
            let m = d.depth[v * d.width + u]
            let reach = simd_distance(box[0], box[7]) / 2
            if m > 0, m < p.depth - reach - 0.2 { score *= 0.2 }
        }
        return (frame, full.insetBy(dx: -full.width * 0.05, dy: -full.height * 0.05).intersection(image).integral, score)
    }

    private static func load(_ url: URL) -> CGImage? {
        CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    /// A szenzorkép fekvő; a világ „fel” iránya alapján forgatjuk talpra.
    private static func orientation(_ cam: CameraView) -> CGImagePropertyOrientation {
        let t = cam.transform, x = t.columns.0.y, y = t.columns.1.y
        if abs(x) > abs(y) { return x > 0 ? .left : .right }
        return y > 0 ? .up : .down
    }
}
