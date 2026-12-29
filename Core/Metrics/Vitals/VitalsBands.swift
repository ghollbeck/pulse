import Foundation

// Stufen und Bezeichnungen folgen den Garmin-Handbüchern (EN/DE, Forerunner 965,
// fēnix 7, vívoactive 5). Die Werte dahinter sind eigene Schätzungen von Pulse.

/// Stresslevel 0–100: Ruhe 0–25, niedrig 26–50, mittel 51–75, hoch 76–100.
public enum StressBand: Int, CaseIterable, Sendable {
    case rest, low, medium, high

    public init(_ value: Double) {
        switch value.rounded() {
        case ..<26: self = .rest
        case ..<51: self = .low
        case ..<76: self = .medium
        default: self = .high
        }
    }

    public func label(_ lang: PulseLanguage) -> String {
        let de = lang == .de
        switch self {
        case .rest: return de ? "Ruhe" : "Rest"
        case .low: return de ? "Niedrig" : "Low"
        case .medium: return de ? "Mittel" : "Medium"
        case .high: return de ? "Hoch" : "High"
        }
    }
}

/// Body Battery 5–100: bis 25 sehr niedrig, bis 50 niedrig, bis 75 mittel, darüber hoch.
public enum BodyBatteryBand: Int, CaseIterable, Sendable {
    case veryLow, low, medium, high

    public init(_ value: Double) {
        switch value.rounded() {
        case ..<26: self = .veryLow
        case ..<51: self = .low
        case ..<76: self = .medium
        default: self = .high
        }
    }

    public func label(_ lang: PulseLanguage) -> String {
        let de = lang == .de
        switch self {
        case .veryLow: return de ? "Sehr niedrig" : "Very low"
        case .low: return de ? "Niedrig" : "Low"
        case .medium: return de ? "Mittel" : "Medium"
        case .high: return de ? "Hoch" : "High"
        }
    }
}

public enum HRVStatus: Int, CaseIterable, Sendable {
    case poor, low, unbalanced, balanced

    public func label(_ lang: PulseLanguage) -> String {
        let de = lang == .de
        switch self {
        case .poor: return de ? "Schlecht" : "Poor"
        case .low: return de ? "Niedrig" : "Low"
        case .unbalanced: return de ? "Unausgewogen" : "Unbalanced"
        case .balanced: return de ? "Ausbalanciert" : "Balanced"
        }
    }
}

/// Trainingsbereitschaft 1–100.
public enum ReadinessBand: Int, CaseIterable, Sendable {
    case poor, low, moderate, high, prime

    public init(score: Int) {
        switch score {
        case ..<25: self = .poor
        case ..<50: self = .low
        case ..<75: self = .moderate
        case ..<95: self = .high
        default: self = .prime
        }
    }

    public func label(_ lang: PulseLanguage) -> String {
        let de = lang == .de
        switch self {
        case .poor: return de ? "Schlecht" : "Poor"
        case .low: return de ? "Niedrig" : "Low"
        case .moderate: return de ? "Mäßig" : "Moderate"
        case .high: return de ? "Hoch" : "High"
        case .prime: return de ? "Optimal" : "Prime"
        }
    }
}

/// Belastungsverhältnis (akut ÷ chronisch).
public enum LoadRatioBand: Int, CaseIterable, Sendable {
    case low, optimal, high, veryHigh

    /// Garmin nennt Stufen mit einer Nachkommastelle, also erst runden.
    public init(_ ratio: Double) {
        switch (ratio * 10).rounded() {
        case ..<8: self = .low
        case ..<15: self = .optimal
        case ..<20: self = .high
        default: self = .veryHigh
        }
    }

    public func label(_ lang: PulseLanguage) -> String {
        let de = lang == .de
        switch self {
        case .low: return de ? "Niedrig" : "Low"
        case .optimal: return "Optimal"
        case .high: return de ? "Hoch" : "High"
        case .veryHigh: return de ? "Sehr hoch" : "Very high"
        }
    }
}

/// Reihenfolge = Anzeige-Reihenfolge der Statusliste.
public enum TrainingStatus: Int, CaseIterable, Sendable {
    case peaking, productive, maintaining, recovery, unproductive, strained, overreaching, detraining

    public func label(_ lang: PulseLanguage) -> String {
        let de = lang == .de
        switch self {
        case .peaking: return de ? "Höchstform" : "Peaking"
        case .productive: return de ? "Formaufbau" : "Productive"
        case .maintaining: return de ? "Formerhalt" : "Maintaining"
        case .recovery: return de ? "Erholung" : "Recovery"
        case .unproductive: return de ? "Unproduktiv" : "Unproductive"
        case .strained: return de ? "Ermüdet" : "Strained"
        case .overreaching: return de ? "Überbelastung" : "Overreaching"
        case .detraining: return de ? "Formverlust" : "Detraining"
        }
    }
}

/// Sleep Score: ab 90 ausgezeichnet, ab 80 gut, ab 60 ausreichend.
public enum SleepScoreBand: Int, CaseIterable, Sendable {
    case poor, fair, good, excellent

    public init(score: Int) {
        switch score {
        case ..<60: self = .poor
        case ..<80: self = .fair
        case ..<90: self = .good
        default: self = .excellent
        }
    }

    public func label(_ lang: PulseLanguage) -> String {
        let de = lang == .de
        switch self {
        case .poor: return de ? "Schlecht" : "Poor"
        case .fair: return de ? "Ausreichend" : "Fair"
        case .good: return de ? "Gut" : "Good"
        case .excellent: return de ? "Ausgezeichnet" : "Excellent"
        }
    }
}

/// Garmin zeigt die Erholungszeit nur als Countdown (höchstens 4 Tage). Diese
/// Stufen sind eine Einteilung von Pulse.
public enum RecoveryTimeBand: Int, CaseIterable, Sendable {
    case recovered, short, medium, long

    public init(hours: Double) {
        switch hours {
        case ..<0.5: self = .recovered
        case ..<24: self = .short
        case ..<48: self = .medium
        default: self = .long
        }
    }

    public func label(_ lang: PulseLanguage) -> String {
        let de = lang == .de
        switch self {
        case .recovered: return de ? "Erholt" : "Recovered"
        case .short: return de ? "Fast erholt" : "Almost recovered"
        case .medium: return de ? "Erholung läuft" : "Recovering"
        case .long: return de ? "Ruhe nötig" : "Rest needed"
        }
    }
}

/// VO2max-Bewertung nach Alter und Geschlecht. Schwellen: Tabelle des Cooper
/// Institute, wie sie Garmin in seinen Handbüchern abdruckt (40./60./80./95. Perzentil).
public enum VO2MaxRating: Int, CaseIterable, Sendable {
    case poor, fair, good, excellent, superior

    private static let male: [[Double]] = [
        [41.7, 45.4, 51.1, 55.4], [40.5, 44.0, 48.3, 54.0], [38.5, 42.4, 46.4, 52.5],
        [35.6, 39.2, 43.4, 48.9], [32.3, 35.5, 39.5, 45.7], [29.4, 32.3, 36.7, 42.1],
    ]
    private static let female: [[Double]] = [
        [36.1, 39.5, 43.9, 49.6], [34.4, 37.8, 42.4, 47.4], [33.0, 36.3, 39.7, 45.3],
        [30.1, 33.0, 36.7, 41.1], [27.5, 30.0, 33.0, 37.8], [25.9, 28.1, 30.9, 36.7],
    ]

    /// Untergrenzen von Ausreichend, Gut, Ausgezeichnet, Überragend.
    public static func thresholds(age: Int, sex: BiologicalSex) -> [Double] {
        let row = min(max(age / 10 - 2, 0), male.count - 1)
        switch sex {
        case .male: return male[row]
        case .female: return female[row]
        case .unspecified: return zip(male[row], female[row]).map { ($0 + $1) / 2 }
        }
    }

    public init(_ value: Double, age: Int, sex: BiologicalSex) {
        let passed = Self.thresholds(age: age, sex: sex).filter { value >= $0 }.count
        self = VO2MaxRating(rawValue: passed) ?? .poor
    }

    public func label(_ lang: PulseLanguage) -> String {
        let de = lang == .de
        switch self {
        case .poor: return de ? "Schlecht" : "Poor"
        case .fair: return de ? "Ausreichend" : "Fair"
        case .good: return de ? "Gut" : "Good"
        case .excellent: return de ? "Ausgezeichnet" : "Excellent"
        case .superior: return de ? "Überragend" : "Superior"
        }
    }
}
