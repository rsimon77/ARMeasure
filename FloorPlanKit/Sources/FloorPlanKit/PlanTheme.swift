import CoreGraphics
import Foundation

/// sRGB szín; a kontrasztarány a WCAG szerint számolva.
public struct RGB: Sendable, Hashable {
    public var r, g, b, a: Double
    public init(_ hex: UInt32, _ alpha: Double = 1) {
        r = Double((hex >> 16) & 255) / 255; g = Double((hex >> 8) & 255) / 255; b = Double(hex & 255) / 255; a = alpha
    }
    public var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    public var luminance: Double {
        func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }
    public func contrast(_ other: RGB) -> Double {
        let x = luminance, y = other.luminance
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
    /// Ez a szín a megadott (átlátszatlan) háttérre keverve.
    public func over(_ base: RGB) -> RGB {
        var c = self
        c.r = r * a + base.r * (1 - a); c.g = g * a + base.g * (1 - a); c.b = b * a + base.b * (1 - a); c.a = 1
        return c
    }
}

/// Az alaprajz (és az app kiemelőszínének) színsémája.
public struct PlanTheme: Sendable, Hashable, Identifiable {
    public var id: String, name: String
    public var background, wall: RGB
    /// Szobakitöltések; több elem esetén szobánként váltakozik.
    public var rooms: [RGB]
    public var text, secondary: RGB
    /// A mért méretek színe.
    public var accent: RGB
    /// A kijelölt fal és a sarokszámok színe.
    public var highlight: RGB
    public var furnitureFill, furnitureStroke, plate: RGB
    public var good, medium, weak: RGB
    public var tintLight, tintDark: RGB
    /// A mért és a szkennelt méretek színének neve a jelmagyarázathoz.
    public var measuredName, scannedName: String

    public func roomFill(_ index: Int) -> RGB { rooms[index % rooms.count] }

    private static func make(_ id: String, _ name: String, background: UInt32, wall: UInt32, rooms: [UInt32], text: UInt32, secondary: UInt32,
                             accent: UInt32, highlight: UInt32? = nil, furniture: (UInt32, UInt32), plate: UInt32, dark: Bool = false,
                             tint: (UInt32, UInt32), measured: String, scanned: String = "Szürke") -> PlanTheme {
        PlanTheme(id: id, name: name, background: RGB(background), wall: RGB(wall), rooms: rooms.map { RGB($0) }, text: RGB(text),
                  secondary: RGB(secondary), accent: RGB(accent), highlight: RGB(highlight ?? accent),
                  furnitureFill: RGB(furniture.0), furnitureStroke: RGB(furniture.1), plate: RGB(plate, 0.82),
                  good: RGB(dark ? 0x4CD07D : 0x23854A), medium: RGB(dark ? 0xFFB938 : 0xB07400), weak: RGB(dark ? 0xFF7066 : 0xD13833),
                  tintLight: RGB(tint.0), tintDark: RGB(tint.1), measuredName: measured, scannedName: scanned)
    }

    public static let classic = make("klasszikus", "Klasszikus", background: 0xFFFFFF, wall: 0x21262E, rooms: [0xFFFFFF],
                                     text: 0x21262E, secondary: 0x666E78, accent: 0x0D59D9, furniture: (0xF0F2F5, 0xB3BAC4),
                                     plate: 0xFFFFFF, tint: (0x0D59D9, 0x3D85F0), measured: "Kék")
    /// Modern zöld: majdnem fekete zöld alap, élénk menta kiemelés.
    public static let mint = make("menta", "Menta", background: 0x07130F, wall: 0xD9F7EA, rooms: [0x0E211A],
                                  text: 0xF1FFF8, secondary: 0x94BDAD, accent: 0x3DF5B0, furniture: (0x143227, 0x2F7A5F),
                                  plate: 0x0E211A, dark: true, tint: (0x047857, 0x12A57A), measured: "Mentazöld")
    public static let blueprint = make("tervrajz", "Tervrajz", background: 0x0E3563, wall: 0xEAF2FF, rooms: [0x124074],
                                       text: 0xFFFFFF, secondary: 0xBDD3EE, accent: 0xFFD866, furniture: (0x174A82, 0x7FA6D6),
                                       plate: 0x0E3563, dark: true, tint: (0x1D5FA8, 0x4A8FDB), measured: "Sárga", scanned: "Világoskék")
    public static let night = make("ejszakai", "Éjszakai", background: 0x0F1115, wall: 0xD5DAE1, rooms: [0x1A1E25],
                                   text: 0xEEF1F5, secondary: 0xA3ACB8, accent: 0x6FB8FF, furniture: (0x252A33, 0x56606E),
                                   plate: 0x1A1E25, dark: true, tint: (0x4B52B8, 0x7C83E8), measured: "Kék")
    public static let terracotta = make("terrakotta", "Terrakotta", background: 0xF8EDE3, wall: 0x7A3A24, rooms: [0xFFF8F1],
                                        text: 0x3B1F14, secondary: 0x76503F, accent: 0xA63D18, furniture: (0xF3E0D0, 0xC4947A),
                                        plate: 0xFFF8F1, tint: (0xA8461F, 0xD46A40), measured: "Téglavörös", scanned: "Barna")
    public static let forest = make("erdo", "Erdő", background: 0xE6E6D3, wall: 0x2F3D22, rooms: [0xF4F1E1],
                                    text: 0x1F2614, secondary: 0x545A3C, accent: 0x6B4A12, furniture: (0xE3E2C8, 0x8F9470),
                                    plate: 0xF4F1E1, tint: (0x4D5E2A, 0x7E9446), measured: "Barna")
    public static let pastel = make("pasztell", "Pasztell", background: 0xFDFCF9, wall: 0x4B4559,
                                    rooms: [0xFCE1DE, 0xDDEEFB, 0xE2F3DC, 0xFFEFD0, 0xECE3FA, 0xDAF3EF],
                                    text: 0x2D2939, secondary: 0x56516A, accent: 0x5637B3, furniture: (0xFBFAFD, 0xA8A2B8),
                                    plate: 0xFFFFFF, tint: (0x6A4BC4, 0x9779E8), measured: "Lila")
    public static let mono = make("fekete-feher", "Fekete-fehér", background: 0xFFFFFF, wall: 0x000000, rooms: [0xFFFFFF],
                                  text: 0x000000, secondary: 0x636363, accent: 0x000000, highlight: 0x0D59D9,
                                  furniture: (0xFFFFFF, 0x8A8A8A), plate: 0xFFFFFF, tint: (0x333333, 0x86868B), measured: "Fekete")

    public static let all = [classic, mint, blueprint, night, terracotta, forest, pastel, mono]
    public static func named(_ id: String) -> PlanTheme { all.first { $0.id == id } ?? classic }
}

public enum AppAppearance: String, Codable, Sendable, CaseIterable {
    case system, light, dark
    public var title: String { switch self { case .system: "Rendszer"; case .light: "Világos"; case .dark: "Sötét" } }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var defaultThickness = 0.10
    public var calibration = Calibration()
    /// A PlanTheme azonosítója.
    public var theme = PlanTheme.classic.id
    public var appearance = AppAppearance.system
    public init() {}
    /// Régi beallitasok.json: a hiányzó (vagy ismeretlen) új kulcsok az alapértéket kapják, a többi megmarad.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        defaultThickness = try c.decodeIfPresent(Double.self, forKey: .defaultThickness) ?? defaultThickness
        calibration = try c.decodeIfPresent(Calibration.self, forKey: .calibration) ?? calibration
        theme = (try? c.decode(String.self, forKey: .theme)) ?? theme
        appearance = (try? c.decode(AppAppearance.self, forKey: .appearance)) ?? appearance
    }
}
