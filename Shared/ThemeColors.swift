import FloorPlanKit
import SwiftUI

extension RGB {
    var color: Color { Color(cgColor: cgColor) }
}

extension PlanTheme {
    /// A sémához tartozó kiemelőszín, világos és sötét változatban.
    #if os(macOS)
    var tintColor: NSColor {
        let light = tintLight.cgColor, dark = tintDark.cgColor
        return NSColor(name: nil) { NSColor(cgColor: $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light) ?? .controlAccentColor }
    }
    var tint: Color { Color(nsColor: tintColor) }
    #else
    var tintColor: UIColor {
        let light = tintLight.cgColor, dark = tintDark.cgColor
        return UIColor { @Sendable traits in UIColor(cgColor: traits.userInterfaceStyle == .dark ? dark : light) }
    }
    var tint: Color { Color(uiColor: tintColor) }
    #endif
}
