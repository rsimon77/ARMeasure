import SwiftUI

/// Menüsor. A Szerkesztés menü visszavonása az ablak UndoManagerét használja, ezért azt nem írjuk felül.
struct AppCommands: Commands {
    let workspace: Workspace
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("A Házfelmérő névjegye") { openWindow(id: "about") }
        }
        CommandGroup(replacing: .newItem) {
            Button("Új ingatlan…") { show { workspace.propertyDraft = .init() } }.keyboardShortcut("n")
            Button("Megnyitás…") { show { workspace.showImporter = true } }.keyboardShortcut("o")
            Divider()
            Button("Küldés iPhone-ra…") { show { workspace.showSend = true } }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(workspace.project == nil)
            Button("Exportálás…") { show { workspace.showExport = true } }
                .keyboardShortcut("e")
                .disabled(workspace.project == nil)
        }
        SidebarCommands()
        CommandGroup(after: .toolbar) {
            ForEach(Array(Workspace.Tab.allCases.enumerated()), id: \.element) { i, tab in
                Button(tab.rawValue) { workspace.tab = tab }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
            }
            Divider()
            Button("Teljes nézet") { workspace.zoomRequest = .fit }.keyboardShortcut("0").disabled(workspace.tab != .plan)
            Button("Nagyítás") { workspace.zoomRequest = .zoomIn }.keyboardShortcut("+").disabled(workspace.tab != .plan)
            Button("Kicsinyítés") { workspace.zoomRequest = .zoomOut }.keyboardShortcut("-").disabled(workspace.tab != .plan)
            Divider()
            Button(workspace.showInspector ? "Vizsgálópanel elrejtése" : "Vizsgálópanel megjelenítése") { workspace.showInspector.toggle() }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .disabled(workspace.tab == .contour)
            Divider()
        }
    }

    /// Bezárt főablaknál előbb újranyitjuk, hogy a lap megjelenhessen.
    private func show(_ action: () -> Void) {
        openWindow(id: "main")
        action()
    }
}
