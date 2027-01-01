import FloorPlanKit
import RoomPlan
import simd

/// Magyar elnevezések a RoomPlan kategóriáihoz.
enum RoomPlanNames {
    static func object(_ c: CapturedRoom.Object.Category) -> String {
        switch c {
        case .storage: "Szekrény"
        case .refrigerator: "Hűtő"
        case .stove: "Tűzhely"
        case .bed: "Ágy"
        case .sink: "Mosdó/mosogató"
        case .washerDryer: "Mosógép/szárító"
        case .toilet: "WC"
        case .bathtub: "Kád"
        case .oven: "Sütő"
        case .dishwasher: "Mosogatógép"
        case .table: "Asztal"
        case .sofa: "Kanapé"
        case .chair: "Szék"
        case .fireplace: "Kandalló"
        case .television: "Televízió"
        case .stairs: "Lépcső"
        @unknown default: "Tárgy"
        }
    }

    static func section(_ l: CapturedRoom.Section.Label) -> String? {
        switch l {
        case .livingRoom: "Nappali"
        case .bedroom: "Hálószoba"
        case .bathroom: "Fürdőszoba"
        case .kitchen: "Konyha"
        case .diningRoom: "Étkező"
        default: nil
        }
    }

    static func instruction(_ i: RoomCaptureSession.Instruction) -> String? {
        switch i {
        case .moveCloseToWall: "Menj közelebb a falhoz"
        case .moveAwayFromWall: "Lépj távolabb a faltól"
        case .slowDown: "Lassíts"
        case .turnOnLight: "Kapcsolj világítást"
        case .lowTexture: "Kevés a részlet: mutasd a sarkokat, ajtókereteket is"
        case .normal: nil
        @unknown default: nil
        }
    }

    static func error(_ e: Error) -> String {
        guard let c = e as? RoomCaptureSession.CaptureError else { return "A szkennelés hibával leállt: \(e.localizedDescription)" }
        return switch c {
        case .deviceTooHot: "A telefon túlmelegedett. Várj pár percet, amíg lehűl."
        case .worldTrackingFailure: "A követés megszakadt. Világosabb környezetben, lassabban mozogva próbáld újra."
        case .exceedSceneSizeLimit: "A helyiség túl nagy egy szkenneléshez. Oszd több részre."
        case .invalidARConfiguration: "Az AR nem indítható ezzel a beállítással. Zárd be, és indítsd újra a szkennelést."
        case .deviceNotSupported: "Ez az eszköz nem támogatja a szobaszkennelést."
        case .internalError: "Belső hiba történt a szkennelés közben. Próbáld újra."
        @unknown default: "Ismeretlen hiba történt a szkennelés közben."
        }
    }
}

extension RawRoom {
    init(_ room: CapturedRoom) {
        self.init()
        walls = room.walls.map(Self.surface)
        doors = room.doors.map(Self.surface)
        windows = room.windows.map(Self.surface)
        openings = room.openings.map(Self.surface)
        hasCurvedWalls = room.walls.contains { $0.curve != nil }
        floor = Self.floorPolygon(room)
        furniture = room.objects.map { o in
            let t = o.transform
            return Furniture(name: RoomPlanNames.object(o.category),
                             center: Vec2(Double(t.columns.3.x), Double(t.columns.3.z)),
                             size: Vec2(Double(o.dimensions.x), Double(o.dimensions.z)),
                             angle: atan2(Double(t.columns.0.z), Double(t.columns.0.x)),
                             height: Double(o.dimensions.y))
        }
    }

    private static func surface(_ s: CapturedRoom.Surface) -> RawSurface {
        RawSurface(id: s.identifier, parentID: s.parentIdentifier,
                   center: s.transform.point(.zero), axis: s.transform.direction(SIMD3(1, 0, 0)),
                   width: Double(s.dimensions.x), height: Double(s.dimensions.y))
    }

    /// A sarkok lehetnek a felület saját vagy a világ koordinátáiban: a falakhoz közelebbi változat a jó.
    private static func floorPolygon(_ room: CapturedRoom) -> [Vec2] {
        func flat(_ p: Vec3) -> Vec2 { Vec2(p.x, p.z) }
        let polygons = room.floors.filter { $0.polygonCorners.count >= 3 }.map { f in
            (world: f.polygonCorners.map { Vec2(Double($0.x), Double($0.z)) },
             local: f.polygonCorners.map { flat(f.transform.point($0)) })
        }
        let walls = Bounds2(room.walls.map { Vec2(Double($0.transform.columns.3.x), Double($0.transform.columns.3.z)) })
        let target = (walls.min + walls.max) / 2
        func miss(_ p: [Vec2]) -> Double { let b = Bounds2(p); return FloorPlanKit.length((b.min + b.max) / 2 - target) }
        let best = polygons.map { miss($0.local) <= miss($0.world) ? $0.local : $0.world }
        return best.max { Polygon.area($0) < Polygon.area($1) } ?? []
    }
}
