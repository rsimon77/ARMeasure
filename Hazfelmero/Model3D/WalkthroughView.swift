import FloorPlanKit
import SwiftUI

private struct SceneHost: UIViewRepresentable {
    let view: WalkARView
    func makeUIView(context: Context) -> WalkARView { view }
    func updateUIView(_ uiView: WalkARView, context: Context) {}
}

/// Világos és sötét képen is olvasható kerek gomb.
private struct HUDButton: ButtonStyle {
    var active = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.body.weight(.semibold)).padding(9)
            .background(active ? AnyShapeStyle(.yellow) : AnyShapeStyle(.black.opacity(0.45)), in: .circle)
            .foregroundStyle(active ? .black : .white)
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

private struct HUDToggle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: { Image(systemName: "tag").frame(width: 24, height: 24) }
            .buttonStyle(HUDButton(active: configuration.isOn))
            .accessibilityLabel("Tárgyak")
            .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

/// Teljes képernyős bejárás és babaház-nézet.
struct WalkthroughView: View {
    @State private var model: WalkController
    @Environment(\.dismiss) private var dismiss
    @State private var showRename = false
    @State private var newName = ""
    private let startMode: WalkController.Mode, startObjects: Bool, startSelection: Bool

    init(content: WalkContent, mode: WalkController.Mode = .walk, objects: Bool = false, selectFirst: Bool = false) {
        _model = State(initialValue: WalkController(content))
        startMode = mode; startObjects = objects; startSelection = selectFirst
    }

    var body: some View {
        ZStack {
            SceneHost(view: model.view)
                .ignoresSafeArea()
                .accessibilityElement()
                .accessibilityLabel("A szoba háromdimenziós képe: \(model.content.title)")
                .accessibilityAction(named: "Lépés előre") { model.step(forward: 0.5) }
                .accessibilityAction(named: "Lépés hátra") { model.step(forward: -0.5) }
                .accessibilityAction(named: "Fordulás balra") { model.turn(.pi / 6) }
                .accessibilityAction(named: "Fordulás jobbra") { model.turn(-.pi / 6) }
            labels.ignoresSafeArea()
            if let s = model.stick { stick(center: s.center, value: s.value).ignoresSafeArea() }
            else if model.mode == .walk, model.loading == nil { restingStick }
            hud
            if let p = model.loading, model.failure == nil {
                ProgressView("Modell betöltése…", value: p).frame(width: 220).padding()
                    .background(.regularMaterial, in: .rect(cornerRadius: 16))
            }
            if let failure = model.failure {
                ContentUnavailableView("A modell nem tölthető be", systemImage: "exclamationmark.triangle", description: Text(failure))
                    .background(.background)
                    .overlay(alignment: .bottom) { Button("Bezárás") { dismiss() }.buttonStyle(.borderedProminent).padding() }
            }
        }
        .environment(\.colorScheme, .dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .task {
            model.showObjects = startObjects
            if startMode != .walk { model.setMode(startMode) }
            await model.load()
            if startSelection {
                try? await Task.sleep(for: .seconds(1))
                model.select(model.labels.first?.id ?? model.furniture.first?.id)
            }
        }
        .onDisappear { model.close() }
        .nameAlert("Tárgy átnevezése", isPresented: $showRename, text: $newName) { name in
            if let f = model.selected { model.rename(f.id, to: name) }
        }
    }

    private var labels: some View {
        ZStack {
            ForEach(model.labels) { l in
                Button { model.select(l.id) } label: {
                    Text(l.text).font(.caption.weight(.semibold))
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(model.selected?.id == l.id ? AnyShapeStyle(.yellow) : AnyShapeStyle(.black.opacity(0.6)), in: .capsule)
                        .foregroundStyle(model.selected?.id == l.id ? .black : .white)
                }
                .buttonStyle(.plain)
                .position(l.point)
                .accessibilityHint("Megmutatja a méreteit")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func stick(center: CGPoint, value: CGVector) -> some View {
        ZStack {
            Circle().fill(.ultraThinMaterial).frame(width: 110, height: 110)
            Circle().fill(.white.opacity(0.85)).frame(width: 48, height: 48).offset(x: value.dx * 40, y: value.dy * 40)
        }
        .position(center)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    private var restingStick: some View {
        ZStack {
            Circle().fill(.ultraThinMaterial).frame(width: 110, height: 110)
            Image(systemName: "arrow.up.and.down.and.arrow.left.and.right").font(.title2).foregroundStyle(.white.opacity(0.7))
        }
        .padding(.leading, 28).padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var hud: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 24, height: 24) }
                    .buttonStyle(HUDButton()).accessibilityLabel("Bezárás")
                Picker("Nézet", selection: Binding(get: { model.mode }, set: { model.setMode($0) })) {
                    ForEach(WalkController.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .background(.black.opacity(0.4), in: .capsule)
                Toggle("Tárgyak", isOn: $model.showObjects)
                    .toggleStyle(HUDToggle())
            }
            Text(model.content.title).font(.footnote.weight(.semibold))
                .padding(.horizontal, 12).padding(.vertical, 6).background(.black.opacity(0.45), in: .capsule)
            if model.showObjects, model.selected == nil, model.loading == nil {
                Text(model.furniture.isEmpty ? "Ebben a szobában nem ismertünk fel bútort."
                     : "A bútorokat és a nagyobb tárgyakat ismeri fel, az apróságokat nem.")
                    .font(.caption2).multilineTextAlignment(.center)
                    .padding(.horizontal, 10).padding(.vertical, 4).background(.ultraThinMaterial, in: .capsule)
            }
            Spacer()
            if let f = model.selected { card(f) }
            else if model.mode == .doll, model.loading == nil {
                Text("Húzd a forgatáshoz, csippentsd a nagyításhoz. Dupla koppintás: odalépsz.")
                    .font(.caption).multilineTextAlignment(.center)
                    .padding(10).background(.ultraThinMaterial, in: .rect(cornerRadius: 12))
            }
            if model.mode == .walk, model.loading == nil { walkControls }
        }
        .padding()
    }

    private var walkControls: some View {
        HStack(alignment: .bottom) {
            Spacer()
            VStack(spacing: 8) {
                Button { model.setGyro(!model.gyro) } label: {
                    Image(systemName: "gyroscope").frame(width: 28, height: 28)
                }
                .buttonStyle(HUDButton(active: model.gyro))
                .accessibilityLabel(model.gyro ? "Nézelődés a telefon mozgatásával: be" : "Nézelődés a telefon mozgatásával: ki")
                Button { model.eye = min(2.2, model.eye + 0.1) } label: { Image(systemName: "chevron.up").frame(width: 28, height: 24) }
                    .buttonStyle(HUDButton()).accessibilityLabel("Szemmagasság növelése")
                Text("\(Format.number(Double(model.eye), 1)) m").font(.caption.monospacedDigit())
                    .padding(.horizontal, 6).background(.black.opacity(0.45), in: .capsule)
                    .accessibilityLabel("Szemmagasság \(Format.number(Double(model.eye), 1)) méter")
                Button { model.eye = max(0.8, model.eye - 0.1) } label: { Image(systemName: "chevron.down").frame(width: 28, height: 24) }
                    .buttonStyle(HUDButton()).accessibilityLabel("Szemmagasság csökkentése")
            }
        }
    }

    private func card(_ f: Furniture) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(model.title(f)).font(.headline)
                Spacer()
                Button { model.select(nil) } label: { Image(systemName: "xmark.circle.fill") }
                    .foregroundStyle(.secondary).accessibilityLabel("Tárgy adatainak bezárása")
            }
            Text("Szélesség \(Format.meters(f.size.x)) · mélység \(Format.meters(f.size.y)) · magasság \(Format.meters(f.height))")
                .font(.footnote)
            if model.content.rename != nil {
                Button("Átnevezés", systemImage: "pencil") { newName = model.title(f); showRename = true }
                    .font(.footnote)
            }
        }
        .padding(12)
        .background(.regularMaterial, in: .rect(cornerRadius: 16))
    }
}
