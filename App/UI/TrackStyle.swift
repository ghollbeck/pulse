import SwiftUI
import UIKit

/// Farbskalen der Karte. Mengen laufen in einem Farbton gleichmäßig in der
/// Helligkeit: auf der dunklen Karte ist hell = hoch, auf der hellen umgekehrt
/// dunkel, damit hohe Werte in beiden Modi am stärksten hervortreten. Steigung,
/// Zonen und Erholung haben eigene Farben, weil ihre Werte eine feste Bedeutung haben.
enum TrackRamp {
    private struct Stops {
        var dark: [UInt32]
        var light: [UInt32]
    }

    private static func stops(_ metric: TrackMetric) -> Stops {
        switch metric {
        case .pulse:
            return Stops(dark: [0x7A2F4C, 0xC22E55, 0xFF4D67, 0xFF9C90, 0xFFE3DA],
                         light: [0xE795A6, 0xE65A78, 0xCC2450, 0x961240, 0x560A2A])
        case .zone:
            // Ruhe, dann die sechs Zonen in den Farben der Belastungsseite.
            return Stops(dark: [0x5B7A99, 0xB4C4D2, 0x35D0BA, 0x2FD673, 0xF5C542, 0xFF9F4A, 0xEF5350],
                         light: [0x9AAFC4, 0x5F7C99, 0x0B8D7E, 0x0E7339, 0xC79200, 0xD05A00, 0xB01818])
        case .effort:
            return Stops(dark: [0x6E3D1C, 0xB85A1E, 0xFF8A3D, 0xFFBE85, 0xFFEBD6],
                         light: [0xEFB078, 0xE58432, 0xC25A08, 0x8C3A00, 0x521F00])
        case .pace:
            return Stops(dark: [0x1C5A54, 0x1F8F82, 0x35D0BA, 0x97EEDD, 0xE6FFF9],
                         light: [0x6CC2B6, 0x2BA193, 0x0E7F74, 0x0A5A54, 0x063835])
        case .speed:
            return Stops(dark: [0x24477A, 0x2C6BC4, 0x4A9DFF, 0x9CCBFF, 0xE8F4FF],
                         light: [0x8DB9EE, 0x4C8FE0, 0x1A64C8, 0x11448C, 0x0A274F])
        case .time:
            return Stops(dark: [0x4A48A8, 0x8550C4, 0xC95FAC, 0xF29079, 0xFFDDA3],
                         light: [0xE9A25C, 0xDB6673, 0xA9429B, 0x6B3099, 0x2F206C])
        case .elevation:
            return Stops(dark: [0x33592E, 0x4F8F3F, 0x86C45A, 0xC6E58E, 0xF6FFDC],
                         light: [0xA3CB7C, 0x6BA64A, 0x3F7F2B, 0x275A1C, 0x13330D])
        case .slope:
            // Bergab blau, eben grau, bergauf orange.
            return Stops(dark: [0x4A9DFF, 0x7FA9D6, 0x9A9A9A, 0xE0A06C, 0xFF8A2B],
                         light: [0x0F55B5, 0x5C8AC4, 0x8A8A8A, 0xCB7D3C, 0xB04A00])
        case .frequency:
            return Stops(dark: [0x6A5320, 0xA9801F, 0xF5C542, 0xFFE08A, 0xFFF8DE],
                         light: [0xE2BC55, 0xC29312, 0x946B00, 0x664900, 0x3A2900])
        case .recovery:
            return Stops(dark: [0xEF5350, 0xF5C542, 0x2FD673], light: [0xC02424, 0xCF9700, 0x0E7339])
        case .stress:
            // Grün = ruhig, wie auf der Stress-Seite.
            return Stops(dark: [0x2FD673, 0xB9D94C, 0xFF9F4A, 0xEF5350], light: [0x0E7339, 0x7D9E00, 0xD05A00, 0xB01818])
        case .bodyBattery, .sleepScore:
            return Stops(dark: [0xEF5350, 0xFF9F4A, 0x35D0BA, 0x4A9DFF], light: [0xB01818, 0xD05A00, 0x0B8D7E, 0x1A64C8])
        case .readiness:
            return Stops(dark: [0xEF5350, 0xFF9F4A, 0x2FD673, 0x4A9DFF, 0x9B8CFF], light: [0xB01818, 0xD05A00, 0x0E7339, 0x1A64C8, 0x6350D0])
        case .sleep:
            return Stops(dark: [0x463C85, 0x6F5FD0, 0x9B8CFF, 0xC9C0FF, 0xF1EEFF],
                         light: [0xB3A8F0, 0x8877E3, 0x6350D0, 0x43339A, 0x251A5E])
        }
    }

    private static let dark = tables(\.dark)
    private static let light = tables(\.light)

    private static func tables(_ path: KeyPath<Stops, [UInt32]>) -> [TrackMetric: [UIColor]] {
        Dictionary(uniqueKeysWithValues: TrackMetric.allCases.map { ($0, table(stops($0)[keyPath: path])) })
    }

    /// Weg ohne Messwert.
    static func neutral(isDark: Bool) -> UIColor {
        UIColor(white: isDark ? 0.52 : 0.45, alpha: 1)
    }

    /// Saum unter vielen Linien, in der Helligkeit der Karte.
    static func casing(isDark: Bool) -> UIColor {
        UIColor(white: isDark ? 0.08 : 1, alpha: 1)
    }

    /// Feste Farbe für MapKit, das dynamische Farben nicht nachzieht. `level` 0–1.
    static func uiColor(_ level: Double, _ metric: TrackMetric, isDark: Bool) -> UIColor {
        guard let colors = (isDark ? dark : light)[metric] else { return neutral(isDark: isDark) }
        let index = Int((min(max(level.isFinite ? level : 0, 0), 1) * Double(colors.count - 1)).rounded())
        return colors[index]
    }

    static func uiColor(_ paint: TrackGeometry.Paint, _ metric: TrackMetric, isDark: Bool) -> UIColor {
        switch paint {
        case .neutral: return neutral(isDark: isDark)
        case .level(let level): return uiColor(level, metric, isDark: isDark)
        case .blend(let from, let to, let fraction):
            return mix(uiColor(from, metric, isDark: isDark), uiColor(to, metric, isDark: isDark), fraction)
        }
    }

    static func color(_ level: Double, _ metric: TrackMetric) -> Color {
        Color(light: uiColor(level, metric, isDark: false), dark: uiColor(level, metric, isDark: true))
    }

    static func gradient(_ metric: TrackMetric) -> LinearGradient {
        LinearGradient(
            colors: (0...8).map { color(Double($0) / 8, metric) },
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    private static func mix(_ a: UIColor, _ b: UIColor, _ fraction: Double) -> UIColor {
        var from = (CGFloat(0), CGFloat(0), CGFloat(0)), to = from, alpha = CGFloat(0)
        a.getRed(&from.0, green: &from.1, blue: &from.2, alpha: &alpha)
        b.getRed(&to.0, green: &to.1, blue: &to.2, alpha: &alpha)
        let f = CGFloat(fraction)
        return UIColor(
            red: from.0 + (to.0 - from.0) * f, green: from.1 + (to.1 - from.1) * f,
            blue: from.2 + (to.2 - from.2) * f, alpha: 1
        )
    }

    private static func table(_ stops: [UInt32]) -> [UIColor] {
        // 96 ist durch 2, 4 und 6 teilbar: Stützstellen treffen genau.
        let steps = 96
        return (0...steps).map { step in
            let position = Double(step) / Double(steps) * Double(stops.count - 1)
            let index = min(Int(position), stops.count - 2)
            return mix(UIColor(hex: stops[index]), UIColor(hex: stops[index + 1]), position - Double(index))
        }
    }
}

extension View {
    /// Schwebendes Glas über der Karte, vor iOS 26 als Material mit Haarlinie.
    @ViewBuilder
    func trackGlass<S: InsettableShape>(in shape: S) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            glassEffect(.regular, in: shape)
        } else {
            trackMaterial(in: shape)
        }
        #else
        trackMaterial(in: shape)
        #endif
    }

    private func trackMaterial<S: InsettableShape>(in shape: S) -> some View {
        background(.ultraThinMaterial, in: shape)
            .overlay(shape.strokeBorder(Theme.textPrimary.opacity(0.12), lineWidth: 0.5).allowsHitTesting(false))
            .shadow(color: .black.opacity(0.2), radius: 17, y: 10)
    }
}
