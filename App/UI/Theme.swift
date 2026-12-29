import SwiftUI
import UIKit

/// Alle Farben passen sich dem Erscheinungsbild an. Flächen und Texte sind
/// reine Graustufen (R = G = B), Farbe tragen nur Daten und Akzente. Im hellen
/// Modus sind Akzente dunkler, damit sie auf Weiß als Text lesbar bleiben.
enum Theme {
    // Flächen
    static let bg = Color(light: 0xF5F5F5, dark: 0x191919)
    /// Sheets und große Flächen über dem Hintergrund.
    static let panel = Color(light: 0xFAFAFA, dark: 0x1E1E1E)
    static let card = Color(light: 0xFFFFFF, dark: 0x232323)
    static let bar = Color(light: 0xFFFFFF, dark: 0x262626)
    /// Spuren, Chips und Bedienelemente auf einer Karte.
    static let cardElevated = Color(light: 0xEBEBEB, dark: 0x323232)
    /// Haarlinien, Trenner und Diagrammraster.
    static let stroke = Color(light: 0xE2E2E2, dark: 0x323232)

    // Texte
    static let textPrimary = Color(light: 0x1A1A1A, dark: 0xF2F2F2)
    static let textSecondary = Color(light: 0x666666, dark: 0xA0A0A0)
    /// Text auf einer Fläche in Akzentfarbe.
    static let onAccent = Color(light: 0xFFFFFF, dark: 0x000000)

    // Daten und Akzente
    static let green = Color(light: 0x0E7339, dark: 0x2FD673)
    static let lime = Color(light: 0x5A7600, dark: 0xB9D94C)
    static let yellow = Color(light: 0x855D00, dark: 0xF5C542)
    static let red = Color(light: 0xC02424, dark: 0xEF5350)
    static let strainBlue = Color(light: 0x1A64C8, dark: 0x4A9DFF)
    static let sleepPurple = Color(light: 0x6350D0, dark: 0x9B8CFF)
    static let teal = Color(light: 0x0A7468, dark: 0x35D0BA)
    static let orange = Color(light: 0xA84A00, dark: 0xFF9F4A)

    static func recoveryColor(zone: RecoveryZone) -> Color {
        switch zone {
        case .green: return green
        case .yellow: return yellow
        case .red: return red
        }
    }

    static func recoveryColor(score: Int) -> Color {
        if score >= 67 { return green }
        if score >= 34 { return yellow }
        return red
    }

    static func stageColor(_ stage: SleepStage) -> Color {
        switch stage {
        case .awake: return Color(light: 0xD0324F, dark: 0xF2617A) // Koralle/Rot – wie „Wach"
        case .rem: return Color(light: 0x0E8C7D, dark: 0x35D0BA) // Cyan/Teal – wie „REM"
        case .light: return Color(light: 0x3F74F0, dark: 0x5B8CFF) // klares Blau – wie „Leicht"
        case .deep: return Color(light: 0x6B4BE0, dark: 0x6B4BE0) // sattes Lila – wie „Tief"
        case .unknown: return textSecondary
        }
    }

    static func stageName(_ stage: SleepStage) -> String {
        let de = Fmt.language == .de
        switch stage {
        case .awake: return de ? "Wach" : "Awake"
        case .rem: return "REM"
        case .light: return de ? "Leicht" : "Light"
        case .deep: return de ? "Tief" : "Deep"
        case .unknown: return de ? "Unbekannt" : "Unknown"
        }
    }

    static func bandColor(_ state: BandState) -> Color {
        switch state {
        case .inRange: return green
        case .above, .below: return orange
        case .noData, .calibrating: return textSecondary
        }
    }

    static func bandLabel(_ state: BandState) -> String {
        let de = Fmt.language == .de
        switch state {
        case .inRange: return de ? "im Bereich" : "in range"
        case .above: return de ? "erhöht" : "elevated"
        case .below: return de ? "niedrig" : "low"
        case .noData: return de ? "keine Daten" : "no data"
        case .calibrating: return de ? "kalibriert" : "calibrating"
        }
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

extension Color {
    /// Farbe, die dem hellen bzw. dunklen Erscheinungsbild folgt.
    init(light: UInt32, dark: UInt32) {
        self.init(light: UIColor(hex: light), dark: UIColor(hex: dark))
    }

    init(light: UIColor, dark: UIColor) {
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .light ? light : dark })
    }
}

/// Formatierungs-Helfer. `language` wird vom AppModel gesetzt und schaltet
/// Locale und feste Texte (Heute/Gestern) um.
enum Fmt {
    /// Aktive Sprache — wird beim Start und bei jedem Wechsel gesetzt.
    static var language: PulseLanguage = .de {
        didSet { rebuildFormatters() }
    }

    private static var locale = Locale(identifier: "de_DE")
    private static var clockFormatter = makeFormatter("HH:mm")
    private static var dayTitleFormatter = makeFormatter("EEEE, d. MMMM")
    private static var dayShortFormatter = makeFormatter("EE d.M.")
    private static var weekdayLetterFormatter = makeFormatter("EEEEE")

    private static func makeFormatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = locale
        f.dateFormat = format
        return f
    }

    private static func rebuildFormatters() {
        locale = Locale(identifier: language.localeIdentifier)
        clockFormatter = makeFormatter("HH:mm")
        dayTitleFormatter = makeFormatter(language == .de ? "EEEE, d. MMMM" : "EEEE, MMMM d")
        dayShortFormatter = makeFormatter(language == .de ? "EE d.M." : "EE M/d")
        weekdayLetterFormatter = makeFormatter("EEEEE")
    }

    /// Minuten → "7:36"
    static func hm(_ minutes: Double) -> String {
        let total = Int(minutes.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    static func clock(_ date: Date) -> String {
        clockFormatter.string(from: date)
    }

    /// Minuten seit Mitternacht → "22:55".
    static func clockFromMinutes(_ minutes: Double) -> String {
        let m = (Int(minutes.rounded()) % 1440 + 1440) % 1440
        return String(format: "%02d:%02d", m / 60, m % 60)
    }

    static func dayTitle(_ key: String) -> String {
        guard let date = DayKey.date(from: key) else { return key }
        if key == DayKey.today() { return language == .de ? "Heute" : "Today" }
        if key == DayKey.addDays(DayKey.today(), -1) { return language == .de ? "Gestern" : "Yesterday" }
        return dayTitleFormatter.string(from: date)
    }

    /// Wie `dayTitle`, aber immer mit Datum statt „Heute“/„Gestern“: für
    /// geteilte Bilder, die später angesehen werden.
    static func dayLong(_ key: String) -> String {
        guard let date = DayKey.date(from: key) else { return key }
        return dayTitleFormatter.string(from: date)
    }

    static func dayMonthYear(_ key: String) -> String {
        guard let date = DayKey.date(from: key) else { return key }
        return date.formatted(.dateTime.day().month(.abbreviated).year().locale(locale))
    }

    /// „März 2024“
    static func monthYear(_ key: String) -> String {
        guard let date = DayKey.date(from: key) else { return key }
        return date.formatted(.dateTime.month(.wide).year().locale(locale))
    }

    static func dayShort(_ key: String) -> String {
        guard let date = DayKey.date(from: key) else { return key }
        return dayShortFormatter.string(from: date)
    }

    static func weekdayLetter(_ key: String) -> String {
        guard let date = DayKey.date(from: key) else { return "?" }
        return weekdayLetterFormatter.string(from: date)
    }

    static func dayNumber(_ key: String) -> String {
        String(key.suffix(2)).hasPrefix("0") ? String(key.suffix(1)) : String(key.suffix(2))
    }

    static func relative(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = locale
        f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: Date())
    }
}
