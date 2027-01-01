import FloorPlanKit
import SwiftUI

/// Beviteli mező, amely Enterre és fókuszvesztéskor ment; a hibás értéket jelzi és nem menti.
struct CommitField: View {
    let title: String
    let value: String
    var unit = ""
    var error = "Érvénytelen érték"
    /// Hamis: a beírt érték nem fogadható el.
    let commit: (String) -> Bool

    @State private var text = ""
    @State private var invalid = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            LabeledContent(title) {
                HStack(spacing: 4) {
                    TextField(title, text: $text)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .focused($focused)
                        .overlay { if invalid { RoundedRectangle(cornerRadius: 5).stroke(.red, lineWidth: 1.5) } }
                        .onSubmit { if save() { focused = false } }
                        .accessibilityLabel(title)
                    if !unit.isEmpty { Text(unit).foregroundStyle(.secondary) }
                }
            }
            if invalid { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .onChange(of: value, initial: true) { _, v in text = v; invalid = false }
        .onChange(of: focused) { _, f in if !f { _ = save() } }
        .onDisappear { _ = save() }
    }

    private func save() -> Bool {
        // Változatlan szöveget nem mentünk: a kerekített kijelzés ne írja felül a pontos értéket.
        guard text != value else { invalid = false; return true }
        invalid = !commit(text)
        return !invalid
    }
}

enum Change {
    /// Előjeles eltérés milliméterben.
    static func millimeters(_ v: Double) -> String { (v > 0.00005 ? "+" : "") + Format.number(abs(v) < 0.00005 ? 0 : v * 1000, 1) + " mm" }
}
