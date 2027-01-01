import FloorPlanKit
import SwiftUI

@main
struct HazfelmeroApp: App {
    @State private var store = ProjectStore()
    /// Megnyitandó `.hazfelmero` fájl (AirDrop, Fájlok).
    @State private var incoming: URL?
    var body: some Scene {
        WindowGroup {
            ProjectListView(incoming: $incoming)
            #if DEBUG
                .modifier(WalkthroughDemo())
            #endif
                .modifier(AppLook(theme: store.theme, appearance: store.settings.appearance))
                .environment(store).environment(\.locale, Locale(identifier: "hu_HU"))
                .onOpenURL { url in
                    if url.isFileURL, url.pathExtension.lowercased() == ProjectArchive.fileExtension { incoming = url }
                }
        }
    }
}

/// Kiemelőszín és megjelenés. Az ablakon állítjuk, így a lapok, teljes képernyős nézetek és riasztások is követik,
/// és a „Rendszer” módra visszaváltás is azonnali.
private struct AppLook: ViewModifier {
    var theme: PlanTheme
    var appearance: AppAppearance
    private struct Key: Equatable { var theme: String, appearance: AppAppearance }

    func body(content: Content) -> some View {
        content.tint(theme.tint).task(id: Key(theme: theme.id, appearance: appearance)) {
            let style: UIUserInterfaceStyle = switch appearance { case .system: .unspecified; case .light: .light; case .dark: .dark }
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                for window in scene.windows {
                    window.overrideUserInterfaceStyle = style
                    window.tintColor = theme.tintColor
                }
            }
        }
    }
}
