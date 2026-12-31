import Foundation

/// Texte der Karte, an einer Stelle für Panel, Legende und VoiceOver.
enum TrackText {
    private static var isGerman: Bool { Fmt.language == .de }
    private static var locale: Locale { Locale(identifier: Fmt.language.localeIdentifier) }
    private static func loc(_ de: String, _ en: String) -> String { isGerman ? de : en }

    // MARK: - Messgrößen

    /// Reihenfolge und Überschriften im Auswahlmenü.
    static func groups(in period: TrackPeriod) -> [(title: String, metrics: [TrackMetric])] {
        let available = TrackMetric.available(in: period)
        return [
            (loc("Herz", "Heart"), [.pulse, .zone, .effort]),
            (loc("Körper", "Body"), [.stress, .bodyBattery]),
            (loc("Bewegung", "Movement"), [.pace, .speed, .time]),
            (loc("Gelände", "Terrain"), [.elevation, .slope]),
            (loc("Über mehrere Tage", "Across days"), [.frequency, .recovery, .readiness, .sleep, .sleepScore]),
        ].map { (title: $0.0, metrics: $0.1.filter(available.contains)) }.filter { !$0.metrics.isEmpty }
    }

    static func name(_ metric: TrackMetric) -> String {
        switch metric {
        case .pulse: return loc("Puls", "Pulse")
        case .zone: return loc("Pulszone", "HR zone")
        case .effort: return loc("Aufwand", "Effort")
        case .pace: return loc("Tempo", "Pace")
        case .speed: return loc("Geschwindigkeit", "Speed")
        case .time: return loc("Uhrzeit", "Time of day")
        case .elevation: return loc("Höhe", "Elevation")
        case .slope: return loc("Steigung", "Slope")
        case .frequency: return loc("Häufigkeit", "Frequency")
        case .recovery: return loc("Erholung", "Recovery")
        case .sleep: return loc("Schlaf", "Sleep")
        case .stress: return "Stress"
        case .bodyBattery: return loc("Energiereserve", "Energy Reserve")
        case .readiness: return loc("Trainingsbereitschaft", "Training Readiness")
        case .sleepScore: return "Sleep Score"
        }
    }

    static func symbol(_ metric: TrackMetric) -> String {
        switch metric {
        case .pulse: return "heart.fill"
        case .zone: return "chart.bar.fill"
        case .effort: return "flame.fill"
        case .pace: return "figure.walk"
        case .speed: return "speedometer"
        case .time: return "clock.fill"
        case .elevation: return "mountain.2.fill"
        case .slope: return "arrow.up.right"
        case .frequency: return "repeat"
        case .recovery: return "bolt.heart.fill"
        case .sleep: return "moon.fill"
        case .stress: return "brain.head.profile"
        case .bodyBattery: return "bolt.fill"
        case .readiness: return "gauge.with.dots.needle.67percent"
        case .sleepScore: return "bed.double.fill"
        }
    }

    /// Nur für Größen, die sich nicht von selbst erklären.
    static func explanation(_ metric: TrackMetric) -> String? {
        switch metric {
        case .effort:
            return loc("Herzschläge über Ruhepuls je 100 m. Weniger heißt: derselbe Weg fiel leichter.",
                       "Heartbeats above resting per 100 m. Lower means the same path felt easier.")
        case .stress:
            return loc("Beim Gehen ist Stress nicht messbar. Dort zeigt die Linie den Verlauf zwischen den Werten davor und danach.",
                       "Stress can\u{2019}t be measured while walking. There the line runs between the values before and after.")
        case .frequency:
            return loc("An wie vielen Tagen du dort unterwegs warst.", "On how many days you passed there.")
        default:
            return nil
        }
    }

    // MARK: - Werte

    static func value(_ value: Double?, _ metric: TrackMetric) -> String {
        guard let value, value.isFinite else { return "–" }
        switch metric {
        case .pace: return TrackFormat.pace(value) ?? "–"
        case .speed: return value < 9.95 ? decimal(value) : whole(value)
        case .time: return hour(value)
        case .slope: return (value.rounded() > 0 ? "+" : "") + whole(value)
        case .pulse, .zone, .effort, .elevation, .frequency, .recovery, .sleep, .stress, .bodyBattery, .readiness, .sleepScore: return whole(value)
        }
    }

    static func unit(_ metric: TrackMetric, _ value: Double? = nil) -> String {
        switch metric {
        case .pulse: return "bpm"
        case .zone, .slope, .recovery, .sleep: return "%"
        case .effort: return loc("Schl./100 m", "beats/100 m")
        case .pace: return "/km"
        case .speed: return "km/h"
        case .time: return loc("Uhr", "")
        case .elevation: return "m"
        case .stress, .bodyBattery, .readiness, .sleepScore: return ""
        case .frequency: return value.map { $0.rounded() == 1 } == true ? loc("Tag", "day") : loc("Tage", "days")
        }
    }

    static func withUnit(_ number: Double?, _ metric: TrackMetric) -> String {
        "\(value(number, metric)) \(unit(metric, number))".trimmingCharacters(in: .whitespaces)
    }

    private static func whole(_ value: Double) -> String {
        let rounded = Int(value.rounded())
        return rounded < 0 ? "\u{2212}\(-rounded)" : "\(rounded)"
    }

    private static func decimal(_ value: Double) -> String {
        String(format: "%.1f", locale: locale, value)
    }

    private static func hour(_ hours: Double) -> String {
        let minutes = Int((hours * 60).rounded())
        return String(format: "%d:%02d", minutes / 60, minutes % 60)
    }

    static func zone(_ band: Int) -> String {
        let labels = StrainEngine.zoneLabels(Fmt.language)
        return band == 0 ? loc("Ruhe", "Rest") : labels[min(band - 1, labels.count - 1)]
    }

    // MARK: - Farbstufen

    /// Wertebereich eines Bands, so knapp, dass alle nebeneinander passen.
    static func band(_ index: Int, of scale: TrackScale) -> String {
        if scale.metric == .zone { return zone(index) }
        let (lower, upper) = scale.bounds(ofBand: index)
        switch scale.metric {
        case .frequency, .recovery, .stress, .bodyBattery, .readiness, .sleepScore:
            // Ganze Zahlen, die Grenzen liegen dazwischen.
            let from = lower.map { Int($0.rounded(.up)) } ?? (scale.metric == .frequency ? 1 : 0)
            guard let upper else { return scale.metric == .frequency ? "\(from)+" : "\(from)–100" }
            let to = Int(upper.rounded(.down))
            return from == to ? "\(from)" : "\(from)–\(to)"
        case .pace:
            // Schnell = wenig Minuten: die Grenzen tauschen die Seiten.
            guard let lower else { return "> \(edge(upper, scale.metric))" }
            guard let upper else { return "< \(edge(lower, scale.metric))" }
            return "\(edge(upper, scale.metric))–\(edge(lower, scale.metric))"
        default:
            guard let lower else { return "< \(edge(upper, scale.metric))" }
            guard let upper else { return "\u{2265} \(edge(lower, scale.metric))" }
            // „−8–−3“ wäre unlesbar.
            return "\(edge(lower, scale.metric))\(lower < 0 ? "…" : "–")\(edge(upper, scale.metric))"
        }
    }

    private static func edge(_ value: Double?, _ metric: TrackMetric) -> String {
        guard let value else { return "" }
        let text: String
        switch metric {
        case .pace: text = TrackFormat.pace(value) ?? "–"
        case .time: text = hour(value)
        case .speed: return value == value.rounded() ? whole(value) : decimal(value)
        default: return whole(value)
        }
        // Volle Minuten bzw. Stunden ohne „:00“.
        return text.hasSuffix(":00") ? String(text.dropLast(3)) : text
    }

    /// Alle Bänder für VoiceOver, vom niedrigsten zum höchsten.
    static func spokenBands(_ scale: TrackScale) -> String {
        (0..<scale.bandCount).map { band($0, of: scale) }.joined(separator: ", ")
    }

    // MARK: - Strecke und Zeit

    static func distance(_ meters: Double) -> String {
        if meters < 1000 { return "\(Int((meters / 10).rounded()) * 10) m" }
        return String(format: meters < 100_000 ? "%.1f km" : "%.0f km", locale: locale, meters / 1000)
    }

    static func clock(_ time: Date, withDay: Bool) -> String {
        withDay
            ? "\(Fmt.dayShort(DayKey.string(from: time))) \(Fmt.clock(time))"
            : Fmt.clock(time)
    }

    /// Titel des Zeitraums: „Diese Woche“, „9. – 15. März“, „März 2026“, „2026“.
    static func title(_ period: TrackPeriod, _ range: ClosedRange<String>) -> String {
        let isCurrent = range.contains(DayKey.today())
        guard let first = DayKey.date(from: range.lowerBound), let last = DayKey.date(from: range.upperBound) else {
            return range.lowerBound
        }
        switch period {
        case .day:
            return Fmt.dayTitle(range.lowerBound)
        case .week:
            if isCurrent { return loc("Diese Woche", "This week") }
            let formatter = DateIntervalFormatter()
            formatter.locale = locale
            formatter.dateTemplate = range.lowerBound.prefix(4) == DayKey.today().prefix(4) ? "dMMM" : "dMMMyyyy"
            return formatter.string(from: first, to: last)
        case .month:
            return format(first, "LLLL yyyy")
        case .year:
            return format(first, "yyyy")
        }
    }

    static func name(_ period: TrackPeriod) -> String {
        switch period {
        case .day: return loc("Tag", "Day")
        case .week: return loc("Woche", "Week")
        case .month: return loc("Monat", "Month")
        case .year: return loc("Jahr", "Year")
        }
    }

    /// Beschriftung unter einem Balken; leer, wo es zu eng würde.
    static func barLabel(_ key: String, _ period: TrackPeriod) -> String {
        guard let date = DayKey.date(from: key) else { return "" }
        switch period {
        case .day: return ""
        case .week: return Fmt.weekdayLetter(key)
        case .month: return ["01", "08", "15", "22", "29"].contains(key.suffix(2)) ? Fmt.dayNumber(key) : ""
        case .year: return format(date, "LLLLL")
        }
    }

    static func barName(_ key: String, _ period: TrackPeriod) -> String {
        guard period == .year, let date = DayKey.date(from: key) else { return Fmt.dayLong(key) }
        return format(date, "LLLL")
    }

    private static func format(_ date: Date, _ pattern: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }

    // MARK: - Zeile unter der großen Zahl

    static func caption(_ headline: TrackHeadline, _ metric: TrackMetric, _ scale: TrackScale?) -> String {
        if metric == .zone, let scale { return loc("Meist: ", "Mostly: ") + zone(scale.mainBand) }
        switch headline.kind {
        case .average: return loc("Durchschnitt", "Average")
        case .typicalTime: return loc("Mitte deiner Wege", "Middle of your paths")
        case .steepest: return loc("Steile Anstiege", "Steep climbs")
        case .mostOften: return loc("Häufigster Weg", "Most frequent path")
        }
    }

    /// Wenn ein Punkt gewählt ist.
    static func caption(_ pick: TrackPick, _ metric: TrackMetric, in scene: TrackScene) -> String {
        // Mit Datum ist die Zeile schon voll.
        if !scene.isSingleDay { return clock(pick.time, withDay: true) }
        var parts = [clock(pick.time, withDay: false)]
        if metric == .zone, let value = scene.value(of: pick, .zone), let scale = scene.scales[.zone] {
            return parts[0] + " · " + zone(scale.band(value))
        }
        switch pick.activity {
        case .none: parts.append(loc("keine Daten", "no data"))
        case .stay: parts.append(loc("Aufenthalt", "Stay"))
        case .transport: parts.append(loc("Unterwegs", "In transit"))
        case .onFoot:
            let other: TrackMetric = metric == .pulse ? .pace : .pulse
            let text = withUnit(scene.value(of: pick, other), other)
            if !text.hasPrefix("–") { parts.append(text) }
        }
        if metric != .pulse, pick.activity == .stay || pick.activity == .transport, let bpm = pick.sample?.bpm {
            parts.append(withUnit(bpm, .pulse))
        }
        return parts.joined(separator: " · ")
    }
}
