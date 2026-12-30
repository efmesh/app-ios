import SwiftUI

/// Two looks: day (readable in direct sun: white, black, strong green) and night (dark, low glare,
/// warm accent). Night is the default after sunset (ThemeMode.auto).
enum ThemeMode: String, CaseIterable, Identifiable {
    case auto, day, night
    var id: String { rawValue }
    var words: String {
        switch self {
        case .auto: return "Automatic (night after sunset)"
        case .day: return "Day"
        case .night: return "Night"
        }
    }
}

struct Palette {
    let night: Bool
    var background: Color { night ? Color(red: 0.04, green: 0.05, blue: 0.05) : .white }
    var card: Color { night ? Color(red: 0.11, green: 0.12, blue: 0.12) : Color(red: 0.95, green: 0.96, blue: 0.95) }
    var text: Color { night ? Color(red: 0.95, green: 0.93, blue: 0.88) : .black }
    var secondary: Color { night ? Color(red: 0.72, green: 0.70, blue: 0.66) : Color(red: 0.25, green: 0.27, blue: 0.27) }
    /// Main action colour. Day: deep forest green (7:1 on white). Night: warm amber (easy on dark-adapted eyes).
    var accent: Color { night ? Color(red: 1.0, green: 0.71, blue: 0.20) : Color(red: 0.05, green: 0.42, blue: 0.20) }
    var onAccent: Color { night ? .black : .white }
    var good: Color { night ? Color(red: 0.45, green: 0.85, blue: 0.55) : Color(red: 0.0, green: 0.45, blue: 0.18) }
    var warn: Color { night ? Color(red: 1.0, green: 0.80, blue: 0.35) : Color(red: 0.62, green: 0.38, blue: 0.0) }
    var bad: Color { night ? Color(red: 1.0, green: 0.45, blue: 0.42) : Color(red: 0.72, green: 0.07, blue: 0.07) }
    /// "You" on the map (matches the map style's #0072B2).
    var you: Color { Color(red: 0.0, green: 0.447, blue: 0.698) }
    var hairline: Color { night ? Color.white.opacity(0.14) : Color.black.opacity(0.12) }
}

private struct PaletteKey: EnvironmentKey { static let defaultValue = Palette(night: false) }
extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

/// Sunset/sunrise (NOAA approximation), good to a few minutes: enough to pick a theme.
enum SunClock {
    static func isNight(at date: Date = Date(), latitude: Double = 43.52, longitude: Double = -86.37) -> Bool {
        guard let (rise, set) = sunriseSunset(date: date, latitude: latitude, longitude: longitude) else { return false }
        return date < rise || date > set
    }

    static func sunriseSunset(date: Date, latitude: Double, longitude: Double) -> (Date, Date)? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let day = Double(cal.ordinality(of: .day, in: .year, for: date) ?? 1)
        let g = 2 * Double.pi / 365 * (day - 1)
        let eqt = 229.18 * (0.000075 + 0.001868 * cos(g) - 0.032077 * sin(g) - 0.014615 * cos(2 * g) - 0.040849 * sin(2 * g))
        let decl = 0.006918 - 0.399912 * cos(g) + 0.070257 * sin(g) - 0.006758 * cos(2 * g) + 0.000907 * sin(2 * g)
            - 0.002697 * cos(3 * g) + 0.00148 * sin(3 * g)
        let lat = latitude * .pi / 180
        let cosH = (cos(90.833 * .pi / 180) / (cos(lat) * cos(decl))) - tan(lat) * tan(decl)
        guard cosH > -1, cosH < 1 else { return nil }
        let ha = acos(cosH) * 180 / .pi
        let noonMin = 720 - 4 * longitude - eqt
        let start = cal.startOfDay(for: date)
        return (start.addingTimeInterval((noonMin - 4 * ha) * 60), start.addingTimeInterval((noonMin + 4 * ha) * 60))
    }
}

/// The map's colour-blind-safe squad palette (map style metadata "efmap:squad_colors"), stable per radio.
enum SquadColors {
    static let hex: [UInt32] = [0xE69F00, 0x009E73, 0xCC79A7, 0xF0E442, 0xD55E00]
    static func index(_ num: UInt32) -> Int { Int(num % 5) }
    static func color(_ num: UInt32) -> Color {
        let h = hex[index(num)]
        return Color(red: Double(h >> 16 & 0xFF) / 255, green: Double(h >> 8 & 0xFF) / 255, blue: Double(h & 0xFF) / 255)
    }
    /// Text on the dot: dark on the light colours.
    static func ink(_ num: UInt32) -> Color { [0, 3].contains(index(num)) ? .black : .white }
}
