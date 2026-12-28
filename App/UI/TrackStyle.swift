import SwiftUI
import UIKit

/// Farbskala der Karte: ein Farbton, dessen Helligkeit gleichmäßig läuft. Auf der
/// dunklen Karte ist hell = hoch bzw. schnell, auf der hellen Karte umgekehrt
/// dunkel, damit die hohen Werte in beiden Modi am stärksten hervortreten.
enum TrackRamp {
    private static let pulseDark = table([0x7A2F4C, 0xC22E55, 0xFF4D67, 0xFF9C90, 0xFFE3DA])
    private static let paceDark = table([0x1C5A54, 0x1F8F82, 0x35D0BA, 0x97EEDD, 0xE6FFF9])
    private static let pulseLight = table([0xE795A6, 0xE65A78, 0xCC2450, 0x961240, 0x560A2A])
    private static let paceLight = table([0x6CC2B6, 0x2BA193, 0x0E7F74, 0x0A5A54, 0x063835])

    /// Weg ohne Messwert.
    static func neutral(isDark: Bool) -> UIColor {
        UIColor(white: isDark ? 0.52 : 0.45, alpha: 1)
    }

    /// Feste Farbe für MapKit, das dynamische Farben nicht nachzieht. `level` 0–1.
    static func uiColor(_ level: Double, _ metric: TrackMetric, isDark: Bool) -> UIColor {
        let colors: [UIColor]
        switch metric {
        case .pulse: colors = isDark ? pulseDark : pulseLight
        case .pace: colors = isDark ? paceDark : paceLight
        }
        let index = Int((min(max(level, 0), 1) * Double(colors.count - 1)).rounded())
        return colors[index]
    }

    static func color(_ level: Double, _ metric: TrackMetric) -> Color {
        Color(light: uiColor(level, metric, isDark: false), dark: uiColor(level, metric, isDark: true))
    }

    static func gradient(_ metric: TrackMetric) -> LinearGradient {
        LinearGradient(
            colors: [0, 0.25, 0.5, 0.75, 1].map { color($0, metric) },
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    private static func table(_ stops: [UInt32]) -> [UIColor] {
        let steps = 96
        return (0...steps).map { step in
            let position = Double(step) / Double(steps) * Double(stops.count - 1)
            let index = min(Int(position), stops.count - 2)
            let fraction = position - Double(index)
            func channel(_ shift: UInt32) -> CGFloat {
                let a = Double((stops[index] >> shift) & 0xFF)
                let b = Double((stops[index + 1] >> shift) & 0xFF)
                return CGFloat((a + (b - a) * fraction) / 255)
            }
            return UIColor(red: channel(16), green: channel(8), blue: channel(0), alpha: 1)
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

/// Texte der Karte, an einer Stelle für Panel und VoiceOver.
enum TrackText {
    static func value(_ value: Double?, _ metric: TrackMetric) -> String {
        guard let value else { return "–" }
        switch metric {
        case .pulse: return "\(Int(value.rounded()))"
        case .pace: return TrackFormat.pace(value) ?? "–"
        }
    }

    static func unit(_ metric: TrackMetric) -> String {
        metric == .pulse ? "bpm" : "/km"
    }

    static func distance(_ meters: Double) -> String {
        if meters < 1000 { return "\(Int((meters / 10).rounded()) * 10) m" }
        let locale = Locale(identifier: Fmt.language.localeIdentifier)
        return String(format: "%.1f km", locale: locale, meters / 1000)
    }

    static func clock(_ time: Date, withDay: Bool) -> String {
        withDay
            ? "\(Fmt.dayShort(DayKey.string(from: time))) \(Fmt.clock(time))"
            : Fmt.clock(time)
    }

    /// Zeile unter der großen Zahl, wenn ein Punkt gewählt ist.
    static func caption(_ pick: TrackPick, _ metric: TrackMetric, withDay: Bool) -> String {
        let de = Fmt.language == .de
        // Mit Datum ist die Zeile schon voll.
        if withDay { return clock(pick.time, withDay: true) }
        var parts = [clock(pick.time, withDay: false)]
        switch pick.activity {
        case .none: parts.append(de ? "keine Daten" : "no data")
        case .stay: parts.append(de ? "Aufenthalt" : "Stay")
        case .transport: parts.append(de ? "Unterwegs" : "In transit")
        case .onFoot:
            let other: TrackMetric = metric == .pulse ? .pace : .pulse
            let text = value(pick.value(for: other), other)
            if text != "–" { parts.append("\(text) \(unit(other))") }
        }
        if metric == .pace, pick.activity == .stay || pick.activity == .transport, let bpm = pick.sample?.bpm {
            parts.append("\(value(bpm, .pulse)) bpm")
        }
        return parts.joined(separator: " · ")
    }
}
