import AVFoundation
import SwiftUI

/// Kameraengedély nélkül magyarázatot és a Beállításokra mutató gombot ad.
struct CameraGate<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var status = AVCaptureDevice.authorizationStatus(for: .video)

    var body: some View {
        Group {
            switch status {
            case .authorized: content
            case .notDetermined:
                ProgressView()
                    .task {
                        _ = await AVCaptureDevice.requestAccess(for: .video)
                        status = AVCaptureDevice.authorizationStatus(for: .video)
                    }
            default:
                ContentUnavailableView {
                    Label("Nincs kamera-hozzáférés", systemImage: "camera.fill")
                } description: {
                    Text("A méréshez engedélyezd a kamerát a Beállításokban.")
                } actions: {
                    Button("Beállítások megnyitása") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Bezárás") { dismiss() }
                }
            }
        }
        .onChange(of: scenePhase) { status = AVCaptureDevice.authorizationStatus(for: .video) }
    }
}
