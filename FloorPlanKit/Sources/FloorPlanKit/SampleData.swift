import Foundation

public enum SampleData {
    public static func project() -> Project {
        func quality(_ g: WallQuality.Grade) -> WallQuality { WallQuality(points: g == .weak ? 90 : 4200, rms: g == .good ? 0.006 : 0.011, coverage: 0.85, shift: 0.008, grade: g) }
        func rect(_ name: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ g: [WallQuality.Grade] = [.good, .good, .medium, .good]) -> Room {
            Room(name: name, corners: [Vec2(x, y), Vec2(x + w, y), Vec2(x + w, y + h), Vec2(x, y + h)], walls: g.map { Wall(quality: quality($0)) }, height: 2.68)
        }
        var living = Room(name: "Nappali", corners: [Vec2(0, 0), Vec2(5.42, 0), Vec2(5.42, 3.1), Vec2(4.2, 3.1), Vec2(4.2, 4.36), Vec2(0, 4.36)],
                          walls: (0..<6).map { Wall(quality: quality($0 == 3 ? .weak : .good)) }, height: 2.7)
        living.openings = [Opening(kind: .window, wallID: living.walls[0].id, position: 0.5, width: 1.8, height: 1.5, sill: 0.9),
                           Opening(kind: .door, wallID: living.walls[1].id, position: 0.6, width: 0.9, height: 2.1),
                           Opening(kind: .opening, wallID: living.walls[4].id, position: 0.4, width: 1.4, height: 2.2)]
        living.furniture = [Furniture(name: "Kanapé", center: Vec2(0.55, 2.1), size: Vec2(2.2, 0.95), angle: .pi / 2, height: 0.8),
                            Furniture(name: "Asztal", center: Vec2(2.4, 2.2), size: Vec2(1.1, 0.6), angle: 0, height: 0.45)]
        living.measurements = [Measurement(target: .wall(living.walls[0].id), value: 5.431, source: .laser)]
        Adjustment.apply(to: &living)
        var bed = rect("Hálószoba", 5.55, 0, 3.6, 3.1)
        bed.openings = [Opening(kind: .window, wallID: bed.walls[0].id, position: 0.5, width: 1.5, height: 1.5, sill: 0.9),
                        Opening(kind: .door, wallID: bed.walls[3].id, position: 0.4, width: 0.9, height: 2.1)]
        bed.furniture = [Furniture(name: "Ágy", center: Vec2(8.05, 1.55), size: Vec2(2.05, 1.7), angle: 0, height: 0.5)]
        var kitchen = rect("Konyha-étkező", 0, 4.5, 4.2, 3.3)
        kitchen.openings = [Opening(kind: .opening, wallID: kitchen.walls[0].id, position: 0.6, width: 1.4, height: 2.2),
                            Opening(kind: .window, wallID: kitchen.walls[3].id, position: 0.5, width: 1.2, height: 1.2, sill: 1)]
        var bath = rect("Fürdő", 4.33, 4.5, 2.2, 2.1, [.good, .medium, .weak, .good])
        bath.openings = [Opening(kind: .door, wallID: bath.walls[3].id, position: 0.5, width: 0.75, height: 2.05)]
        var project = Project(name: "Mintaház", levels: [Level(name: "Földszint", rooms: [living, bed, kitchen, bath])])
        project.kind = .house
        return project
    }
}
