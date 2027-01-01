import Foundation

public struct Project: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var name: String
    public var created = Date()
    public var modified = Date()
    public var levels: [Level]
    /// Az egyes AR-koordinátarendszerek helye az alaprajzon.
    public var origins: [ScanOrigin] = []
    /// Az ingatlan fajtája (régi mentésekben hiányzik).
    public var kind: PropertyKind?
    public init(name: String, levels: [Level] = [Level(name: "Földszint")]) { self.name = name; self.levels = levels }
}

public enum PropertyKind: String, Codable, Sendable, CaseIterable { case house, flat, other }

public struct ScanOrigin: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var placement = Rigid2()
    public init(id: UUID = UUID(), placement: Rigid2 = Rigid2()) { self.id = id; self.placement = placement }
}

public struct Level: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var name: String
    public var rooms: [Room] = []
    public init(name: String, rooms: [Room] = []) { self.name = name; self.rooms = rooms }
    public var area: Double { rooms.reduce(0) { $0 + $1.area } }
}

public struct Room: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var name: String
    /// A szkennelésből kapott (LiDAR-ral finomított) sarkok; a kézi mérések ezt nem írják felül.
    public var scannedCorners: [Vec2]
    /// Kiegyenlített sarkok: ezek adják az alaprajzot. A fal `i` a sarok `i` és `i+1` között van.
    public var corners: [Vec2]
    public var walls: [Wall]
    public var height: Double
    public var heightSource: MeasureSource = .scan
    public var openings: [Opening] = []
    public var furniture: [Furniture] = []
    public var partitions: [Partition] = []
    public var measurements: [Measurement] = []
    public var squared = false
    public var placement = Rigid2()
    public var originID: UUID?
    public var captureFile: String?
    /// A mentett LiDAR-pontok (ScanPoints) fájlja.
    public var pointsFile: String?
    /// Felismert, de még el nem fogadott részletek.
    public var suggestions: [DetailSuggestion]?
    /// A szkennelt alak az első kontúrszerkesztés előtt.
    public var original: RoomOutline?

    public init(name: String, corners: [Vec2], walls: [Wall]? = nil, height: Double) {
        self.name = name; scannedCorners = corners; self.corners = corners
        self.walls = walls ?? corners.map { _ in Wall() }; self.height = height
    }
    public var area: Double { Polygon.area(corners) }
    public var perimeter: Double { Polygon.perimeter(corners) }
    public func wallIndex(_ id: UUID) -> Int? { walls.firstIndex { $0.id == id } }
    public func wallLength(_ i: Int) -> Double { length(corners[(i + 1) % corners.count] - corners[i]) }
    public func scannedWallLength(_ i: Int) -> Double {
        length(scannedCorners[(i + 1) % scannedCorners.count] - scannedCorners[i])
    }
    public func measurements(forWall id: UUID) -> [Measurement] { measurements.filter { $0.target == .wall(id) } }

    /// Az egész szobát átméretezi (kalibráció).
    public mutating func scale(by k: Double) {
        scannedCorners = scannedCorners.map { $0 * k }; corners = corners.map { $0 * k }; height *= k
        for i in openings.indices { openings[i].width *= k; openings[i].height *= k; openings[i].sill *= k; openings[i].depth = openings[i].depth.map { $0 * k } }
        for i in furniture.indices { furniture[i].center *= k; furniture[i].size *= k; furniture[i].height *= k }
        for i in partitions.indices { partitions[i].a *= k; partitions[i].b *= k }
    }
}

public struct Wall: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    /// Nem látott, csak a sokszög lezárásához felvett él.
    public var isVirtual: Bool
    public var quality: WallQuality?
    public init(id: UUID = UUID(), isVirtual: Bool = false, quality: WallQuality? = nil) {
        self.id = id; self.isVirtual = isVirtual; self.quality = quality
    }
}

public struct WallQuality: Codable, Hashable, Sendable {
    public enum Grade: String, Codable, Sendable { case good, medium, weak }
    public var points: Int
    /// Az illesztett síktól mért szórás, méterben.
    public var rms: Double
    /// A fal hosszának mekkora részéről van mélységadat (0–1).
    public var coverage: Double
    /// A RoomPlan-falhoz képesti eltolás, méterben.
    public var shift: Double
    public var grade: Grade
    public init(points: Int, rms: Double, coverage: Double, shift: Double, grade: Grade) {
        self.points = points; self.rms = rms; self.coverage = coverage; self.shift = shift; self.grade = grade
    }
}

public struct Opening: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case door, window, opening, niche }
    public var id = UUID()
    public var kind: Kind
    public var wallID: UUID
    /// A nyílás közepe a fal hosszának arányában (0–1).
    public var position: Double
    public var width: Double
    public var height: Double
    public var sill: Double
    /// A falfülke mélysége; más nyílásnál nil.
    public var depth: Double?
    public init(kind: Kind, wallID: UUID, position: Double, width: Double, height: Double, sill: Double = 0, depth: Double? = nil) {
        self.depth = depth; self.kind = kind; self.wallID = wallID; self.position = position
        self.width = width; self.height = height; self.sill = sill
    }
}

public struct Furniture: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var name: String
    public var center: Vec2
    public var size: Vec2
    public var angle: Double
    public var height: Double
    public init(name: String, center: Vec2, size: Vec2, angle: Double, height: Double) {
        self.name = name; self.center = center; self.size = size; self.angle = angle; self.height = height
    }
}

/// A kontúr szerkesztés előtti állapota.
public struct RoomOutline: Codable, Hashable, Sendable {
    public var corners: [Vec2], walls: [Wall], openings: [Opening], measurements: [Measurement], suggestions: [DetailSuggestion]?
}

/// A LiDAR-pontokból felismert finom részlet.
public struct DetailSuggestion: Codable, Identifiable, Hashable, Sendable {
    /// recess: padlótól mennyezetig kifelé ugró falrész; projection: befelé ugró (pillér, kémény); niche: falfülke.
    public enum Kind: String, Codable, Sendable { case recess, projection, niche }
    public var id = UUID()
    public var kind: Kind
    /// A részlet két vége a fal vonalán, a szoba `scannedCorners` koordinátáiban, a fal irányában.
    public var a: Vec2, b: Vec2
    /// Mindig pozitív, méterben.
    public var depth: Double
    /// Alsó él a padlótól és magasság, méterben.
    public var sill: Double, height: Double
    /// 0–1; 0,7 fölött alapból elfogadásra jelöljük.
    public var confidence: Double
    public init(kind: Kind, a: Vec2, b: Vec2, depth: Double, sill: Double, height: Double, confidence: Double) {
        self.kind = kind; self.a = a; self.b = b; self.depth = depth
        self.sill = sill; self.height = height; self.confidence = confidence
    }
    public var width: Double { length(b - a) }
}

public struct Partition: Codable, Hashable, Sendable {
    public var a: Vec2, b: Vec2
    public init(a: Vec2, b: Vec2) { self.a = a; self.b = b }
}

public enum MeasureSource: String, Codable, Sendable, CaseIterable {
    case scan, laser, tape, arPlane, arPoint
    /// Feltételezett mérési bizonytalanság (1 szigma), méterben.
    public var sigma: Double {
        switch self {
        case .laser: 0.002
        case .tape: 0.004
        case .arPlane: 0.008
        case .arPoint: 0.015
        case .scan: 0.02
        }
    }
    public var title: String {
        switch self {
        case .scan: "Szkennelés"
        case .laser: "Lézeres távmérő"
        case .tape: "Mérőszalag"
        case .arPlane: "AR fal–fal"
        case .arPoint: "AR pont–pont"
        }
    }
}

public struct Measurement: Codable, Identifiable, Hashable, Sendable {
    public enum Target: Codable, Hashable, Sendable { case wall(UUID), diagonal(Int, Int) }
    public var id = UUID()
    public var target: Target
    public var value: Double
    public var source: MeasureSource
    public init(target: Target, value: Double, source: MeasureSource) {
        self.target = target; self.value = value; self.source = source
    }
}
