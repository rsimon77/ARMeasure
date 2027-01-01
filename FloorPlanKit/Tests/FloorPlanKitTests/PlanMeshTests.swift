import Foundation
import simd
import Testing
@testable import FloorPlanKit

@Suite struct PlanMeshTests {
    private let rect = [Vec2(0, 0), Vec2(4, 0), Vec2(4, 3), Vec2(0, 3)]
    private let ell = [Vec2(0, 0), Vec2(5, 0), Vec2(5, 4), Vec2(2.4, 4), Vec2(2.4, 3), Vec2(0, 3)]

    /// Zárt: minden irányított él pontosan annyiszor fordul elő, mint a fordítottja; a térfogat pozitív.
    private func checkClosed(_ mesh: PlanMesh) {
        for s in mesh.solids {
            var edges: [SIMD2<UInt32>: Int] = [:]
            for t in stride(from: 0, to: s.indices.count, by: 3) {
                for k in 0..<3 {
                    let a = s.indices[t + k], b = s.indices[t + (k + 1) % 3]
                    edges[SIMD2(a, b), default: 0] += 1
                }
            }
            #expect(edges.allSatisfy { edges[SIMD2($0.key.y, $0.key.x)] == $0.value }, "\(s.kind)")
            #expect(s.volume > 0, "\(s.kind)")
        }
    }

    @Test func szobaTerfogatai() {
        var r = Room(name: "A", corners: rect, height: 2.5)
        r.furniture = [Furniture(name: "Asztal", center: Vec2(2, 1.5), size: Vec2(1, 0.5), angle: 0.3, height: 0.8)]
        let m = PlanMesh.room(r, thickness: 0.1)
        checkClosed(m)
        #expect(abs(m.volume(.floor) - 12 * 0.05) < 1e-4)
        #expect(abs(m.volume(.wall) - Float((4.2 * 3.2 - 12) * 2.5)) < 1e-3)
        #expect(abs(m.volume(.furniture) - 0.4) < 1e-4)
        #expect(m.solids.filter { $0.kind == .wall }.count == 4)
    }

    @Test func nyilasokEsFulke() {
        var r = Room(name: "A", corners: rect, height: 2.5)
        r.openings = [
            Opening(kind: .door, wallID: r.walls[0].id, position: 0.5, width: 0.9, height: 2.1),
            Opening(kind: .window, wallID: r.walls[1].id, position: 0.5, width: 1.2, height: 1.2, sill: 0.9),
            Opening(kind: .niche, wallID: r.walls[2].id, position: 0.5, width: 1, height: 1, sill: 0.5, depth: 0.05),
        ]
        let m = PlanMesh.room(r, thickness: 0.1)
        checkClosed(m)
        let full = (4.2 * 3.2 - 12) * 2.5, holes = 0.9 * 2.1 * 0.1 + 1.2 * 1.2 * 0.1 + 1 * 1 * 0.05
        #expect(abs(m.volume(.wall) - Float(full - holes)) < 1e-3)
        #expect(m.solids.filter { $0.kind == .glass }.count == 1)
    }

    @Test func kifeleMutatoNormalisok() {
        let r = Room(name: "A", corners: ell, height: 2.6)
        let m = PlanMesh.room(r, thickness: 0.12)
        checkClosed(m)
        // Minden fal belső lapjának normálisa a szoba felé néz: a lap elé lépve a szobában vagyunk.
        for s in m.solids where s.kind == .wall {
            var inner = 0
            for t in 0..<s.indices.count / 3 {
                let c = (0..<3).reduce(SIMD3<Float>.zero) { $0 + s.positions[Int(s.indices[3 * t + $1])] } / 3
                let n = s.normal(t), front = c + n * 0.01
                if abs(n.y) < 0.5, Polygon.contains(ell, Vec2(Double(front.x), Double(front.z))) { inner += 1 }
            }
            #expect(inner >= 2)
        }
    }

    @Test func konkavSzoba() {
        let r = Room(name: "A", corners: ell, height: 2.6)
        let m = PlanMesh.room(r, thickness: 0.1)
        checkClosed(m)
        #expect(abs(m.volume(.floor) - Float(Polygon.area(ell) * 0.05)) < 1e-4)
        // Derékszögű sokszög körüli sáv: kerület · t + 4t².
        let ring = Polygon.perimeter(ell) * 0.1 + 4 * 0.01
        #expect(abs(m.volume(.wall) - Float(ring * 2.6)) < 1e-3)
        #expect(PlanMesh.triangulate(ell).count == 4)
    }

    @Test func szintKozosFallal() {
        var a = Room(name: "A", corners: rect, height: 2.5)
        let b = Room(name: "B", corners: [Vec2(4.2, 0), Vec2(7, 0), Vec2(7, 3), Vec2(4.2, 3)], height: 2.5)
        a.openings = [Opening(kind: .door, wallID: a.walls[1].id, position: 0.5, width: 0.9, height: 2)]
        let m = PlanMesh.level([a, b], thickness: 0.1)
        checkClosed(m)
        #expect(m.solids.filter { $0.kind == .floor }.count == 2)
        // A közös fal mindkét fele át van törve, pedig az ajtót csak az egyik szobában vettük fel.
        let shared = m.solids.filter { $0.kind == .wall && $0.positions.count > 8 }
        #expect(shared.count == 2)
        #expect(abs(shared[0].volume - shared[1].volume) < 0.05)
    }

    @Test func virtualisFalEsElvalaszto() {
        var r = Room(name: "A", corners: rect, height: 2.5)
        r.walls[0].isVirtual = true
        r.partitions = [Partition(a: Vec2(1, 1), b: Vec2(2, 1))]
        let m = PlanMesh.room(r, thickness: 0.1)
        checkClosed(m)
        #expect(m.solids.filter { $0.kind == .wall }.count == 4)
    }
}
