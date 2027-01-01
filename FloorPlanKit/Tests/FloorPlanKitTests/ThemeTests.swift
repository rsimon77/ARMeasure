import CoreGraphics
import Foundation
import Testing
@testable import FloorPlanKit

@Suite struct ThemeTests {
    @Test func textIsReadableOnEveryTheme() {
        #expect(PlanTheme.all.count == 8); #expect(Set(PlanTheme.all.map(\.id)).count == 8)
        #expect(PlanTheme.all[1] == .mint)
        for t in PlanTheme.all {
            for bg in [t.background] + t.rooms {
                for c in [t.text, t.secondary, t.accent] {
                    #expect(c.contrast(bg) >= 4.5, "\(t.name)")
                    #expect(c.contrast(t.plate.over(bg)) >= 4.5, "\(t.name) felirattábla")
                }
                for q in [t.good, t.medium, t.weak] { #expect(q.contrast(bg) >= 2.5, "\(t.name) minőség") }
            }
            #expect(t.secondary.contrast(t.furnitureFill) >= 4.5, "\(t.name) bútor")
            #expect(t.wall.contrast(t.background) >= 4.5, "\(t.name) fal")
            #expect(t.tintLight.contrast(RGB(0xFFFFFF)) >= 4.5, "\(t.name) tint")
            #expect(t.tintDark.contrast(RGB(0x000000)) >= 4.5 && t.tintDark.contrast(RGB(0xFFFFFF)) >= 3, "\(t.name) sötét tint")
            let q = [t.good, t.medium, t.weak]
            for i in 0..<3 { for j in (i + 1)..<3 {
                #expect(abs(q[i].r - q[j].r) + abs(q[i].g - q[j].g) + abs(q[i].b - q[j].b) > 0.35, "\(t.name)")
            } }
        }
    }
    @Test func oldSettingsLoadWithoutLoss() throws {
        var full = AppSettings()
        full.defaultThickness = 0.23; full.calibration = Calibration(pairs: [.init(raw: 4, reference: 4.02)])
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(full)) as? [String: Any])
        json["theme"] = nil; json["appearance"] = nil
        let old = try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old == full)
        json["appearance"] = "ismeretlen"
        #expect(try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: json)) == full)
        full.theme = PlanTheme.pastel.id; full.appearance = .dark
        #expect(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(full)) == full)
    }
    @Test func oldProjectWithoutKindLoads() throws {
        var p = SampleData.project(); p.kind = nil
        let data = try JSONEncoder().encode(p)
        #expect(!String(decoding: data, as: UTF8.self).contains("\"kind\":\"house\""))
        #expect(try JSONDecoder().decode(Project.self, from: data) == p)
    }
    @Test func nicheIsANotchNotADoubleOpening() {
        var a = Room(name: "a", corners: rect(3, 3), height: 2.6), b = Room(name: "b", corners: rect(3, 3), height: 2.6)
        b.placement.offset = Vec2(3.12, 0)
        a.openings = [Opening(kind: .niche, wallID: a.walls[1].id, position: 0.5, width: 0.9, height: 2, depth: 0.5)]
        b.openings = [Opening(kind: .niche, wallID: b.walls[3].id, position: 0.5, width: 0.9, height: 2, depth: 0.05)]
        let placed = LevelLayout(rooms: [a, b]).rooms.flatMap(\.openings)
        #expect(placed.allSatisfy { !$0.isDuplicate })
        #expect(abs(placed[0].nicheDepth - 0.12 * 0.85) < 1e-9); #expect(abs(placed[1].nicheDepth - 0.05) < 1e-9)
        let level = Level(name: "l", rooms: [a])
        #expect(DXFExport.make(level, thickness: 0.1).contains("FULKEK\r\n"))
        let csv = CSVExport.files(Project(name: "p", levels: [level]), thickness: 0.1)[2].content
        #expect(csv.contains("Mélység (m)")); #expect(csv.contains(";0,500\r\n"))
    }
    @Test func themedExportsRender() throws {
        var p = SampleData.project()
        let wall = p.levels[0].rooms[1].walls[1].id
        p.levels[0].rooms[1].openings.append(Opening(kind: .niche, wallID: wall, position: 0.5, width: 1.2, height: 2, depth: 0.3))
        for t in PlanTheme.all {
            var o = PlanRenderer.Options(); o.theme = t
            let png = try #require(PDFExport.png(p.levels[0], thickness: 0.15, options: o, longSide: 1600))
            let pdf = PDFExport.make(p, paper: .a4, scale: nil, thickness: 0.15, options: o)
            #expect(!pdf.isEmpty)
            if let dir = ProcessInfo.processInfo.environment["OUT"] {
                try png.write(to: URL(filePath: dir + "/\(t.id).png")); try pdf.write(to: URL(filePath: dir + "/\(t.id).pdf"))
            }
        }
    }
}
