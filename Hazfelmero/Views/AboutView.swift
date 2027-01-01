import SwiftUI

struct AboutView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var taps = 0

    private var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "–") (\(info?["CFBundleVersion"] as? String ?? "–"))"
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: "square.split.bottomrightquarter")
                        .font(.system(size: 46, weight: .medium)).foregroundStyle(.white)
                        .frame(width: 96, height: 96)
                        .background(.tint, in: .rect(cornerRadius: 22))
                        .accessibilityHidden(true)
                    Text("Házfelmérő").font(.title.bold())
                    Text("Verzió \(version)").font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
            Section {
                Text("Készítette: Robert Simon").frame(maxWidth: .infinity).listRowSeparator(.hidden)
                Button { taps += 1 } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "cat.fill")
                            .font(.largeTitle).foregroundStyle(.orange)
                            .symbolEffect(.bounce, value: reduceMotion ? 0 : taps)
                            .accessibilityHidden(true)
                        Text("Cicus").font(.largeTitle.weight(.semibold).width(.expanded))
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .sensoryFeedback(.impact(flexibility: .soft), trigger: taps)
                .accessibilityLabel("Cicus")
            }
            Section {
                Label("A mérések és a fotók a telefonon maradnak.", systemImage: "lock.iphone")
            }
        }
        .navigationTitle("Névjegy")
        .navigationBarTitleDisplayMode(.inline)
    }
}
