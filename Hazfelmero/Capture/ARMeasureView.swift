import ARKit
import FloorPlanKit
import SwiftUI

enum ARMeasureMode: String, CaseIterable { case planes, points }

struct ARMeasureView: View {
    var title = "AR-mérés"
    var initialMode = ARMeasureMode.planes
    /// Nyers (kalibráció nélküli) méter és forrás (.arPlane / .arPoint). nil = szabad mérés.
    var onResult: ((Double, MeasureSource) -> Void)?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if ARWorldTrackingConfiguration.isSupported, ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            CameraGate { MeasureScreen(title: title, initialMode: initialMode, onResult: onResult) }
        } else {
            ContentUnavailableView {
                Label("Az AR-mérés itt nem érhető el", systemImage: "ruler")
            } description: {
                Text("LiDAR-szenzoros iPhone kell hozzá (a szimulátorban nem működik).")
            } actions: {
                Button("Bezárás") { dismiss() }.buttonStyle(.borderedProminent)
            }
        }
    }
}

private struct SceneHost: UIViewRepresentable {
    let view: ARSCNView
    func makeUIView(context: Context) -> ARSCNView { view }
    func updateUIView(_ uiView: ARSCNView, context: Context) {}
}

private struct MeasureScreen: View {
    let title: String
    let initialMode: ARMeasureMode
    let onResult: ((Double, MeasureSource) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(ProjectStore.self) private var store
    @State private var model = ARMeasureModel()

    var body: some View {
        ZStack {
            SceneHost(view: model.view).ignoresSafeArea()
            crosshair.ignoresSafeArea()
            VStack(spacing: 10) {
                header
                Spacer()
                panel
            }
            .padding()
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            model.mode = initialMode
            model.start()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            model.stop()
        }
    }

    private var crosshair: some View {
        ZStack {
            Image(systemName: "plus").font(.title.weight(.light))
            Circle().stroke(.white.opacity(0.5), lineWidth: 3).frame(width: 64, height: 64)
            Circle().trim(from: 0, to: model.progress ?? 0)
                .stroke(.yellow, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .frame(width: 64, height: 64)
        }
        .foregroundStyle(.white)
        .shadow(radius: 2)
        .allowsHitTesting(false)
    }

    private var header: some View {
        VStack(spacing: 8) {
            HStack {
                Button("Bezárás", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly).buttonStyle(.borderedProminent).tint(.gray)
                Spacer()
                Text(title).font(.headline).padding(.horizontal, 12).padding(.vertical, 6).background(.regularMaterial, in: .capsule)
                Spacer()
            }
            Picker("Mérési mód", selection: $model.mode) {
                Text("Fal–fal").tag(ARMeasureMode.planes)
                Text("Pont–pont").tag(ARMeasureMode.points)
            }
            .pickerStyle(.segmented)
            .background(.regularMaterial, in: .rect(cornerRadius: 8))
        }
    }

    private var panel: some View {
        VStack(spacing: 10) {
            if let message = model.message {
                Label(message, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.orange)
            }
            if let r = model.result {
                let scale = store.settings.calibration.scale
                Text(Format.precise(r.distance * scale)).font(.largeTitle.bold().monospacedDigit())
                Text("becsült bizonytalanság: ± \(Int((r.sigma * 1000).rounded(.up))) mm")
                    .font(.footnote).foregroundStyle(.secondary)
                HStack {
                    Button("Újra") { model.reset() }.buttonStyle(.bordered)
                    if let onResult {
                        Button("Használom") {
                            onResult(r.distance, model.mode == .planes ? .arPlane : .arPoint)
                            dismiss()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .controlSize(.large)
            } else {
                Text(hint).font(.callout).multilineTextAlignment(.center)
                HStack {
                    if !model.captures.isEmpty { Button("Újra") { model.reset() }.buttonStyle(.bordered) }
                    Button(model.captures.isEmpty ? "1. rögzítése" : "2. rögzítése", systemImage: "scope") { model.capture() }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.progress != nil)
                }
                .controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(.regularMaterial, in: .rect(cornerRadius: 20))
    }

    private var hint: String {
        if model.progress != nil { return "Tartsd mozdulatlanul…" }
        let first = model.captures.isEmpty
        return switch model.mode {
        case .planes:
            first ? "Célozz sima falrészre (vagy padlóra), és rögzítsd." : "Fordulj a szemközti, párhuzamos felület (fal vagy mennyezet) felé, és rögzítsd."
        case .points:
            first ? "Célozd a kezdőpontot, kicsit az éltől beljebb, és rögzítsd." : "Célozd a végpontot, és rögzítsd."
        }
    }
}
