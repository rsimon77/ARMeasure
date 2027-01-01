import FloorPlanKit
import SwiftUI

struct SettingsView: View {
    @Environment(ProjectStore.self) private var store
    @State private var showAdd = false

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
                Text("A színséma az alaprajzra, az exportált PDF- és PNG-fájlokra és az app kiemelőszínére is vonatkozik.")
            }
            Section { Model3DSwitch() }
            Section {
                Stepper(value: Binding(get: { Int((store.settings.defaultThickness * 100).rounded()) },
                                       set: { store.settings.defaultThickness = Double($0) / 100 }), in: 5...60) {
                    LabeledContent("Alap falvastagság", value: "\(Int((store.settings.defaultThickness * 100).rounded())) cm")
                }
            } footer: { Text("Ott használjuk, ahol a vastagság nem mérhető a szomszéd szobából.") }
            Section {
                ForEach(calibration.pairs) { p in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("App: \(Format.precise(p.raw)) · valós: \(Format.precise(p.reference))")
                        if p.isUsable {
                            Text("Ebből adódó korrekció: \(percent(p.reference / p.raw))").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("Nem használható: legalább 1 m-es táv és legfeljebb 3% eltérés kell.")
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
                .onDelete { store.settings.calibration.pairs.remove(atOffsets: $0) }
                Button("Mérési pár hozzáadása", systemImage: "plus") { showAdd = true }
                LabeledContent("Alkalmazott korrekció", value: percent(calibration.scale)).bold()
            } header: { Text("Kalibráció") } footer: {
                Text("Mérj meg az appal egy-két hosszabb, pontosan ismert (lézerrel vagy mérőszalaggal ellenőrzött) távolságot. A különbségekből az app méretarány-korrekciót számol. A korrekció csak az új szkennelésekre és AR-mérésekre hat, a meglévő szobák nem változnak.")
            }
            Section {
                NavigationLink { AboutView() } label: { Label("Névjegy", systemImage: "info.circle") }
            }
        }
        .navigationTitle("Beállítások")
        .sheet(isPresented: $showAdd) { CalibrationPairSheet() }
    }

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
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12)], spacing: 12) {
            ForEach(PlanTheme.all) { theme in
                let selected = theme.id == store.theme.id
                Button { store.settings.theme = theme.id } label: {
                    VStack(spacing: 6) {
                        preview(theme)
                            .frame(height: 100)
                            .clipShape(.rect(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary),
                                                                                     lineWidth: selected ? 3 : 1))
                        Label(theme.name, systemImage: selected ? "checkmark.circle.fill" : "circle")
                            .font(.footnote.weight(selected ? .bold : .regular))
                    }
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
            let s = Self.sample.bounds.size, scale = min((size.width - 16) / s.x, (size.height - 16) / s.y)
            var options = PlanRenderer.Options()
            options.theme = theme; options.dimensions = false; options.labels = false; options.fontSize = 6
            let renderer = PlanRenderer(layout: Self.sample, options: options, scale: scale,
                                        origin: CGPoint(x: (size.width - s.x * scale) / 2, y: (size.height - s.y * scale) / 2))
            context.withCGContext { renderer.draw(in: $0) }
            // A mért méretek színe.
            context.draw(Text("5,43 m").font(.system(size: 10, weight: .semibold)).foregroundStyle(theme.accent.color),
                         at: CGPoint(x: size.width - 26, y: size.height - 12))
        }
    }
}

private struct CalibrationPairSheet: View {
    @Environment(ProjectStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var raw = ""
    @State private var reference = ""
    /// Az AR-mérés pontos értéke (a mező kerekített szövege helyett).
    @State private var measured: (value: Double, text: String)?
    @State private var showMeasure = false

    private var pair: Calibration.Pair? {
        let r = measured?.text == raw ? measured?.value : Input.length(raw)
        guard let r, let ref = Input.length(reference) else { return nil }
        return Calibration.Pair(raw: r, reference: ref)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Az app mérése (korrekció nélkül)") {
                    DecimalField(title: "App szerint", text: $raw)
                    Button("Mérés AR-ral", systemImage: "arkit") { showMeasure = true }
                }
                Section {
                    DecimalField(title: "Valós hossz", text: $reference)
                } header: { Text("Referencia") } footer: {
                    if let pair, !pair.isUsable {
                        Text("Ez a pár nem lesz figyelembe véve: legalább 1 m-es táv és legfeljebb 3% eltérés kell.")
                            .foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle("Új mérési pár")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Mégse") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Mentés") {
                        if let pair { store.settings.calibration.pairs.append(pair); dismiss() }
                    }
                    .disabled(pair == nil)
                }
            }
            .fullScreenCover(isPresented: $showMeasure) {
                ARMeasureView(title: "Kalibrációs mérés", initialMode: .planes, onResult: { value, _ in
                    raw = Input.string(value)
                    measured = (value, raw)
                    showMeasure = false
                })
            }
        }
    }
}
