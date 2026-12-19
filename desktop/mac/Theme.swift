import SwiftUI
import AppKit

struct MonitorTheme: Decodable, Identifiable, Equatable {
    let id: String
    let name: String
    let tagline: String?
    let inspired: String?
    let credit: String?
    let dark: [String]
    let light: [String]
    /// Panel fill strength per appearance, computed from the wallpaper's luminance so ink stays readable.
    let glass: Glass?

    struct Glass: Decodable, Equatable { let dark: Double; let light: Double }

    static let storageKey = "colorTheme"
    static let standard = MonitorTheme(id: "graphite", name: "Graphite", tagline: nil, inspired: nil, credit: nil,
        dark: ["000000", "161714", "DFE0DD"], light: ["E6E6E4", "F3F4F2", "161714"], glass: nil)

    /// Fill opacity for glass panels/capsules (1 = solid, graphite default).
    func glassStrength(dark: Bool) -> Double {
        if id == "graphite" { return 1 }
        guard let glass else { return dark ? 0.55 : 0.62 }
        return min(1, max(0, dark ? glass.dark : glass.light))
    }

    /// Fill opacity with the user's Glass transparency applied (0–100 %; 100 % → 12 % fill, nearly clear).
    func glassStrength(dark: Bool, transparency: Double) -> Double {
        let base = glassStrength(dark: dark)
        if id == "graphite" { return 1 }
        let t = min(100, max(0, transparency)) / 100
        return max(0.12, base - t * max(0, base - 0.12))
    }
    static let all: [MonitorTheme] = {
        guard let url = Bundle.main.url(forResource: "themes", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let themes = try? JSONDecoder().decode([MonitorTheme].self, from: data), !themes.isEmpty
        else { return [standard] }
        return themes
    }()
    static func named(_ id: String) -> MonitorTheme { all.first { $0.id == id } ?? standard }

    var artImage: NSImage? {
        guard let url = Bundle.main.url(forResource: id, withExtension: "png", subdirectory: "art") else { return nil }
        return NSImage(contentsOf: url)
    }

    /// One sharp 2880×1800 wallpaper per theme, shared by dark and light.
    func backgroundImage(dark: Bool) -> NSImage? {
        guard let url = Bundle.main.url(forResource: id, withExtension: "jpg", subdirectory: "bg") else { return nil }
        return NSImage(contentsOf: url)
    }

    func colors(dark useDark: Bool) -> (background: Color, panel: Color, accent: Color, ink: Color) {
        let colors = (useDark ? dark : light).compactMap { UInt32($0, radix: 16) }.map { hex in
            Color(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255,
                  blue: Double(hex & 255) / 255)
        }
        let ink: Color = useDark ? .smoke : .graphite
        guard colors.count == 3 else { return (useDark ? .black : Color(white: 0.90), useDark ? .graphite : .pearl, ink, ink) }
        return (colors[0], colors[1], colors[2], ink)
    }
}

private struct MonitorThemeKey: EnvironmentKey { static let defaultValue = MonitorTheme.standard }
extension EnvironmentValues {
    var monitorTheme: MonitorTheme {
        get { self[MonitorThemeKey.self] }
        set { self[MonitorThemeKey.self] = newValue }
    }
}
