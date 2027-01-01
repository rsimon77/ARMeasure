import FloorPlanKit
import SwiftUI

extension View {
    /// Névbekérő ablak.
    func nameAlert(_ title: String, isPresented: Binding<Bool>, text: Binding<String>, onSave: @escaping (String) -> Void) -> some View {
        alert(title, isPresented: isPresented) {
            TextField("Név", text: text)
            Button("Mégse", role: .cancel) {}
            Button("Mentés") {
                let name = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { onSave(name) }
            }
        }
    }
}

struct QualityBadge: View {
    let wall: Wall
    var body: some View {
        let (text, color): (String, Color) = if wall.isVirtual { ("Nem látott", .gray) } else {
            switch wall.quality?.grade {
            case .good: ("Jó", .green)
            case .medium: ("Közepes", .orange)
            case .weak: ("Gyenge", .red)
            case nil: ("Nincs LiDAR-adat", .gray)
            }
        }
        Text(text).font(.caption.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
            .accessibilityLabel("LiDAR-minőség: \(text)")
    }
}

/// Feliratozott tizedes beviteli mező.
struct DecimalField: View {
    let title: String
    @Binding var text: String
    var unit = "m"
    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                TextField("0,000", text: $text)
                    #if os(iOS)
                    .keyboardType(.decimalPad)
                    #endif
                    .multilineTextAlignment(.trailing)
                    .accessibilityLabel(title)
                Text(unit).foregroundStyle(.secondary)
            }
        }
    }
}

enum Input {
    /// Elfogadható falhossz vagy magasság, méterben.
    static func length(_ s: String) -> Double? {
        Format.parse(s).flatMap { (0.05...50).contains($0) ? $0 : nil }
    }
    /// Nulla is megengedett (parapet, távolság).
    static func offset(_ s: String) -> Double? {
        let t = s.replacingOccurrences(of: ",", with: ".").filter { !$0.isWhitespace }
        return Double(t).flatMap { (0...50).contains($0) ? $0 : nil }
    }
    static func string(_ v: Double) -> String { Format.number(v, 3) }
}
