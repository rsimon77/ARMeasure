import FloorPlanKit
import SwiftUI

struct MacSettingsView: View {
    var body: some View {
        TabView {
            Tab("Általános", systemImage: "gearshape") { GeneralSettings() }
            Tab("Névjegy", systemImage: "info.circle") { MacAboutView() }
        }
        .frame(width: 560, height: 700)
    }
}

private struct GeneralSettings: View {
    @Environment(ProjectStore.self) private var store

    var body: some View {
        let calibration = store.settings.calibration
        Form {
            Section {
                ThemeGrid()
                Picker("Megjelenés", selection: Binding(get: { store.settings.appearance }, set: { store.settings.appearance = $0 })) {
                    ForEach(AppAppearance.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            } header: { Text("Megjelenés") } footer: {
                note("A színséma az alaprajzra, az exportált PDF- és PNG-fájlokra és az app kiemelőszínére is vonatkozik.")
            }
            Section {
                Stepper(value: Binding(get: { Int((store.settings.defaultThickness * 100).rounded()) },
                                       set: { store.settings.defaultThickness = Double($0) / 100 }), in: 5...60) {
                    LabeledContent("Alap falvastagság", value: "\(Int((store.settings.defaultThickness * 100).rounded())) cm")
                }
            } footer: { note("Ott használjuk, ahol a vastagság nem mérhető a szomszéd szobából.") }
            Section {
                ForEach(calibration.pairs) { p in
                    LabeledContent("App: \(Format.precise(p.raw)) · valós: \(Format.precise(p.reference))",
                                   value: p.isUsable ? percent(p.reference / p.raw) : "nem használható")
                }
                LabeledContent("Alkalmazott korrekció", value: percent(calibration.scale)).bold()
            } header: { Text("Kalibráció") } footer: {
                note("A korrekciót a telefon számolja ismert hosszúságú távolságok méréséből, és csak az ott készülő új szkennelésekre és AR-mérésekre hat. Mérési párt a telefonos appban lehet felvenni.")
            }
            Section("Adatok") {
                Button("Adatmappa megnyitása a Finderben", systemImage: "folder") {
                    try? FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(store.root)
                }
                .help(store.root.path(percentEncoded: false))
            }
        }
        .formStyle(.grouped)
    }

    private func note(_ s: String) -> some View { Text(s).font(.caption).foregroundStyle(.secondary) }

    private func percent(_ scale: Double) -> String {
        let v = (scale - 1) * 100
        return (v >= 0 ? "+" : "") + Format.number(v, 2) + " %"
    }
}

/// A színsémák élő alaprajz-előnézettel.
private struct ThemeGrid: View {
    @Environment(ProjectStore.self) private var store
    private static let sample = LevelLayout(rooms: SampleData.project().levels[0].rooms, defaultThickness: 0.14)

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
            ForEach(PlanTheme.all) { theme in
                let selected = theme.id == store.theme.id
                Button { store.settings.theme = theme.id } label: {
                    VStack(spacing: 5) {
                        preview(theme)
                            .frame(height: 78)
                            .clipShape(.rect(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? AnyShapeStyle(theme.tint) : AnyShapeStyle(.quaternary),
                                                                                    lineWidth: selected ? 3 : 1))
                        Label(theme.name, systemImage: selected ? "checkmark.circle.fill" : "circle")
                            .font(.caption.weight(selected ? .bold : .regular))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(theme.name) színséma")
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(.vertical, 4)
    }

    private func preview(_ theme: PlanTheme) -> some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(theme.background.color))
            let s = Self.sample.bounds.size, scale = min((size.width - 14) / s.x, (size.height - 14) / s.y)
            var options = PlanRenderer.Options()
            options.theme = theme; options.dimensions = false; options.labels = false; options.fontSize = 6
            let renderer = PlanRenderer(layout: Self.sample, options: options, scale: scale,
                                        origin: CGPoint(x: (size.width - s.x * scale) / 2, y: (size.height - s.y * scale) / 2))
            context.withCGContext { renderer.draw(in: $0) }
            // A mért méretek színe.
            context.draw(Text("5,43 m").font(.system(size: 9, weight: .semibold)).foregroundStyle(theme.accent.color),
                         at: CGPoint(x: size.width - 22, y: size.height - 10))
        }
    }
}

struct MacAboutView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var taps = 0

    private var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "–") (\(info?["CFBundleVersion"] as? String ?? "–"))"
    }

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable().frame(width: 128, height: 128).accessibilityHidden(true)
            VStack(spacing: 4) {
                Text("Házfelmérő").font(.title.bold())
                Text("Verzió \(version)").font(.subheadline).foregroundStyle(.secondary)
            }
            Text("Készítette: Robert Simon")
            Button { taps += 1 } label: {
                HStack(spacing: 12) {
                    Image(systemName: "cat.fill")
                        .font(.largeTitle).foregroundStyle(.orange)
                        .symbolEffect(.bounce, value: reduceMotion ? 0 : taps)
                        .accessibilityHidden(true)
                    Text("Cicus").font(.largeTitle.weight(.semibold).width(.expanded))
                }
                .padding(.vertical, 8).padding(.horizontal, 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Cicus")
            .accessibilityLabel("Cicus")
            Label("A mérések és a fotók a saját gépeiden maradnak.", systemImage: "lock")
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
