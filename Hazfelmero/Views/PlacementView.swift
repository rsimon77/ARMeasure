import FloorPlanKit
import SwiftUI

/// Szoba (vagy az együtt szkennelt szobák) kézi mozgatása és forgatása.
struct PlacementView: View {
    let projectID: UUID, roomID: UUID
    @Environment(ProjectStore.self) private var store
    @State private var step = 10
    @State private var angle = 5
    @State private var together = true
    @State private var initial: (rooms: [UUID: Rigid2], origins: [ScanOrigin])?
    @State private var rotation: Double?
    @State private var frame: Bounds2?

    var body: some View {
        if let project = store.project(projectID),
           let level = project.levels.first(where: { $0.rooms.contains { $0.id == roomID } }),
           let room = level.rooms.first(where: { $0.id == roomID }) {
            content(project, level, room)
        } else {
            ContentUnavailableView("A szoba nem található", systemImage: "questionmark.square.dashed")
        }
    }

    private func content(_ project: Project, _ level: Level, _ room: Room) -> some View {
        let hasSiblings = room.originID != nil && project.levels.flatMap(\.rooms).contains { $0.id != roomID && $0.originID == room.originID }
        var options = PlanRenderer.Options()
        options.selectedWall = nil
        options.furniture = false
        return VStack(spacing: 0) {
            PlanCanvas(rooms: level.rooms, thickness: store.settings.defaultThickness, options: options,
                       rotation: rotation, frame: frame)
            VStack(spacing: 12) {
                Text("Mozgatott szoba: \(room.name)").font(.headline)
                if hasSiblings { Toggle("Az együtt szkennelt szobákkal együtt", isOn: $together) }
                Picker("Lépésköz", selection: $step) {
                    ForEach([1, 5, 10, 50], id: \.self) { Text("\($0) cm").tag($0) }
                }
                .pickerStyle(.segmented)
                HStack(spacing: 12) {
                    arrow("arrow.left", "Balra", Vec2(-1, 0))
                    arrow("arrow.up", "Fel", Vec2(0, -1))
                    arrow("arrow.down", "Le", Vec2(0, 1))
                    arrow("arrow.right", "Jobbra", Vec2(1, 0))
                }
                Picker("Forgatás lépése", selection: $angle) {
                    ForEach([1, 5, 90], id: \.self) { Text("\($0)°").tag($0) }
                }
                .pickerStyle(.segmented)
                HStack(spacing: 12) {
                    button("rotate.left", "Forgatás balra") { turn(-1, hasSiblings) }
                    button("rotate.right", "Forgatás jobbra") { turn(1, hasSiblings) }
                    Button("Visszaállítás") { undo() }.buttonStyle(.bordered)
                }
            }
            .padding()
            .background(.bar)
        }
        .navigationTitle("Elhelyezés")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard initial == nil else { return }
            let rooms = project.levels.flatMap(\.rooms)
            initial = (Dictionary(uniqueKeysWithValues: rooms.map { ($0.id, $0.placement) }), project.origins)
            let layout = LevelLayout(rooms: level.rooms, defaultThickness: store.settings.defaultThickness)
            rotation = layout.rotation
            // Ráhagyás, hogy a mozgatott szoba látható maradjon.
            var b = layout.bounds
            if !b.isEmpty { b.add(b.min - Vec2(1, 1)); b.add(b.max + Vec2(1, 1)) }
            frame = b
        }
    }

    private func arrow(_ icon: String, _ label: String, _ direction: Vec2) -> some View {
        button(icon, label) {
            // A képernyőirányt vissza kell forgatni a tárolt koordinátákba.
            let d = Rigid2(angle: -(rotation ?? 0)).rotate(direction * (Double(step) / 100))
            move(Rigid2(offset: d), together)
        }
        .buttonRepeatBehavior(.enabled)
    }

    private func button(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).frame(maxWidth: .infinity, minHeight: 28) }
            .buttonStyle(.bordered)
            .accessibilityLabel(label)
    }

    private func turn(_ sign: Double, _ hasSiblings: Bool) {
        guard let room = store.room(project: projectID, room: roomID) else { return }
        let center = room.placement.apply(Bounds2(room.corners).center)
        move(.rotation(sign * Double(angle) * .pi / 180, around: center), together && hasSiblings)
    }

    private func move(_ t: Rigid2, _ group: Bool) {
        store.update(projectID) { p in
            let origin = p.levels.flatMap(\.rooms).first { $0.id == roomID }?.originID
            let shared = group ? origin : nil
            for l in p.levels.indices {
                for r in p.levels[l].rooms.indices {
                    let room = p.levels[l].rooms[r]
                    if room.id == roomID || (shared != nil && room.originID == shared) {
                        p.levels[l].rooms[r].placement = room.placement.then(t)
                    }
                }
            }
            guard let shared else { return }
            if let k = p.origins.firstIndex(where: { $0.id == shared }) { p.origins[k].placement = p.origins[k].placement.then(t) }
            else { p.origins.append(ScanOrigin(id: shared, placement: t)) }
        }
    }

    private func undo() {
        guard let initial else { return }
        store.update(projectID) { p in
            for l in p.levels.indices {
                for r in p.levels[l].rooms.indices {
                    if let old = initial.rooms[p.levels[l].rooms[r].id] { p.levels[l].rooms[r].placement = old }
                }
            }
            p.origins = initial.origins
        }
    }
}
