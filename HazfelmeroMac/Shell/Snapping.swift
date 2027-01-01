import FloorPlanKit
import Foundation

/// Mozgatott szobák illesztése a többi szoba falához és sarkához (rajzkoordinátákban).
enum Snapping {
    /// Kiegészítő eltolás. Szemközti falaknál a falvastagság marad köztük, azonos irányúak egy vonalba kerülnek.
    static func offset(moving: [LevelLayout.PlacedRoom], fixed: [LevelLayout.PlacedRoom], thickness: Double, tolerance: Double) -> Vec2 {
        var found: [(n: Vec2, d: Double)] = []
        for m in moving.flatMap(\.edges) {
            for f in fixed.flatMap(\.edges) {
                let parallel = dot(m.dir, f.dir)
                guard abs(parallel) > 0.996 else { continue }
                let facing = parallel < 0
                // A fal mentén mért távolság a két szakasz között.
                let t0 = dot(m.a - f.a, f.dir), t1 = dot(m.b - f.a, f.dir)
                guard max(min(t0, t1) - f.length, -max(t0, t1)) < (facing ? 0.2 : 1.5) else { continue }
                let d = (facing ? thickness : 0) - dot((m.a + m.b) / 2 - f.a, f.out)
                if abs(d) < tolerance { found.append((f.out, d)) }
            }
        }
        guard let first = found.min(by: { abs($0.d) < abs($1.d) }) else { return .zero }
        var out = first.n * first.d
        // Második irányban (közel merőlegesen) is illesztünk: így áll sarokra.
        if let second = found.filter({ abs(dot($0.n, first.n)) < 0.2 }).min(by: { abs($0.d) < abs($1.d) }) { out += second.n * second.d }
        return out
    }
}
