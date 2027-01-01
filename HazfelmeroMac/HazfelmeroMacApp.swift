import FloorPlanKit
import SwiftUI

@main
struct HazfelmeroMacApp: App {
    @State private var workspace = Workspace(store: ProjectStore(root: Self.dataFolder))

    /// Fejlesztői próbához a `-adatok <mappa>` kapcsolóval más mappa adható meg.
    static var dataFolder: URL {
        let a = ProcessInfo.processInfo.arguments
        let url: URL = if let i = a.firstIndex(of: "-adatok"), a.indices.contains(i + 1) { URL(filePath: a[i + 1], directoryHint: .isDirectory) }
        else { .applicationSupportDirectory.appending(path: "Hazfelmero", directoryHint: .isDirectory) }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    var body: some Scene {
        Window("Házfelmérő", id: "main") {
            MainWindow().modifier(AppEnvironment(workspace: workspace))
        }
        .defaultSize(width: 1320, height: 840)
        .commands { AppCommands(workspace: workspace) }

        Window("Névjegy", id: "about") {
            MacAboutView().modifier(AppEnvironment(workspace: workspace))
        }
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        Settings { MacSettingsView().modifier(AppEnvironment(workspace: workspace)) }
    }
}

/// Közös környezet, színséma és világos/sötét mód minden ablakhoz.
private struct AppEnvironment: ViewModifier {
    let workspace: Workspace

    func body(content: Content) -> some View {
        content
            .environment(workspace).environment(workspace.store).environment(\.locale, Locale(identifier: "hu_HU"))
            .tint(workspace.store.theme.tint)
            .onChange(of: workspace.store.settings.appearance, initial: true) { _, appearance in
                NSApplication.shared.appearance = switch appearance {
                case .system: nil
                case .light: NSAppearance(named: .aqua)
                case .dark: NSAppearance(named: .darkAqua)
                }
            }
    }
}
