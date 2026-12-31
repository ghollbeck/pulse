import Foundation

// MARK: - Schlaf

public enum SleepStage: String, Codable, CaseIterable, Sendable {
    case awake
    case light
    case deep
    case rem
    case unknown

    /// Mappt Google-Health-API-Enums (uppercase) und Fitbit-Legacy-Werte.
    public init(apiValue: String) {
        switch apiValue.uppercased() {
        case "AWAKE", "WAKE", "RESTLESS": self = .awake
        case "LIGHT", "ASLEEP": self = .light
        case "DEEP": self = .deep
        case "REM": self = .rem
        default: self = .unknown
        }
    }

    public var isAsleep: Bool {
        self == .light || self == .deep || self == .rem
    }
}

public struct StageSpan: Codable, Hashable, Sendable {
    public var stage: SleepStage
    public var start: Date
    public var end: Date

    public init(stage: SleepStage, start: Date, end: Date) {
        self.stage = stage
        self.start = start
        self.end = end
    }

    public var minutes: Double {
        max(0, end.timeIntervalSince(start) / 60)
    }
}

public struct SleepSession: Codable, Hashable, Sendable {
    public var id: String
    public var start: Date
    public var end: Date
    public var minutesAsleep: Double
    public var minutesAwake: Double
    public var stages: [StageSpan]
    public var isMainSleep: Bool

    public init(
        id: String,
        start: Date,
        end: Date,
        minutesAsleep: Double,
        minutesAwake: Double,
        stages: [StageSpan] = [],
        isMainSleep: Bool = true
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.minutesAsleep = minutesAsleep
        self.minutesAwake = minutesAwake
        self.stages = stages
        self.isMainSleep = isMainSleep
    }

    public var minutesInBed: Double {
        max(0, end.timeIntervalSince(start) / 60)
    }

    /// Schlafeffizienz in Prozent (Schlafzeit / Zeit im Bett).
    public var efficiency: Double? {
        guard minutesInBed > 0 else { return nil }
        return min(100, minutesAsleep / minutesInBed * 100)
    }

    public func minutes(in stage: SleepStage) -> Double {
        stages.filter { $0.stage == stage }.reduce(0) { $0 + $1.minutes }
    }

    public var stageMinutes: [SleepStage: Double] {
        var result: [SleepStage: Double] = [:]
        for span in stages {
            result[span.stage, default: 0] += span.minutes
        }
        return result
    }
}

// MARK: - Herzfrequenz

public struct HRSample: Codable, Hashable, Sendable {
    /// Zeitstempel (Minutenauflösung nach Downsampling)
    public var t: Date
    public var bpm: Double

    public init(t: Date, bpm: Double) {
        self.t = t
        self.bpm = bpm
    }
}

// MARK: - Herzfrequenzvariabilität

public struct HRVSample: Codable, Hashable, Sendable {
    /// Beginn des Messfensters (Fitbit: 5 Minuten, nur im Schlaf)
    public var t: Date
    public var rmssd: Double // ms

    public init(t: Date, rmssd: Double) {
        self.t = t
        self.rmssd = rmssd
    }
}

// MARK: - Schritte im Tagesverlauf

/// Schritte je 5-Minuten-Abschnitt. Unterscheidet Gehen von Anspannung, wenn
/// der Puls steigt.
public struct StepSample: Codable, Hashable, Sendable {
    public static let bucket: TimeInterval = 300
    /// Beginn des Abschnitts
    public var t: Date
    public var count: Double

    public init(t: Date, count: Double) {
        self.t = t
        self.count = count
    }

    /// Verteilt Intervalle auf Abschnitte, je Tag. Längere Intervalle als eine
    /// Viertelstunde sagen nichts über den Zeitpunkt und fallen heraus.
    public static func buckets(_ samples: [SamplePoint]) -> [String: [StepSample]] {
        var sums: [Double: Double] = [:]
        for sample in samples where sample.value.isFinite && sample.value > 0 {
            let start = sample.time.timeIntervalSince1970
            let end = max(sample.end?.timeIntervalSince1970 ?? start + 60, start + 1)
            guard end - start <= 15 * 60 else { continue }
            var cursor = start
            while cursor < end {
                let slot = floor(cursor / bucket) * bucket
                let next = min(end, slot + bucket)
                sums[slot, default: 0] += sample.value * (next - cursor) / (end - start)
                cursor = next
            }
        }
        return Dictionary(grouping: sums.map { StepSample(t: Date(timeIntervalSince1970: $0.key), count: ($0.value * 10).rounded() / 10) }) {
            DayKey.string(from: $0.t)
        }.mapValues { $0.sorted { $0.t < $1.t } }
    }
}

// MARK: - Workouts

public struct Workout: Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var start: Date
    public var end: Date
    public var averageHR: Double?
    public var calories: Double?
    /// Berechneter Strain-Wert (0–21), wird von der StrainEngine gesetzt.
    public var strain: Double?
    /// Googles Sportart, z. B. „BASKETBALL“. Fehlt bei Einträgen aus älteren Versionen.
    public var type: String?
    public var distanceMeters: Double?

    public init(
        id: String,
        name: String,
        start: Date,
        end: Date,
        averageHR: Double? = nil,
        calories: Double? = nil,
        strain: Double? = nil,
        type: String? = nil,
        distanceMeters: Double? = nil
    ) {
        self.type = type
        self.distanceMeters = distanceMeters
        self.id = id
        self.name = name
        self.start = start
        self.end = end
        self.averageHR = averageHR
        self.calories = calories
        self.strain = strain
    }

    public var durationMinutes: Double {
        max(0, end.timeIntervalSince(start) / 60)
    }
}

// MARK: - Profil

/// Biologisches Geschlecht — nötig, weil die Alters-Normwerte (VO₂max, HRV,
/// Ruhepuls) geschlechtsspezifisch sind. "unspecified" nutzt gemittelte Kurven.
public enum BiologicalSex: String, Codable, CaseIterable, Sendable {
    case male
    case female
    case unspecified

    /// Mappt Google-/Fitbit-Enums ("MALE"/"FEMALE", "male"…).
    public init(apiValue: String?) {
        switch apiValue?.uppercased() {
        case "MALE", "M": self = .male
        case "FEMALE", "F": self = .female
        default: self = .unspecified
        }
    }

    public var label: String {
        switch self {
        case .male: return "Männlich"
        case .female: return "Weiblich"
        case .unspecified: return "Keine Angabe"
        }
    }
}

public struct UserProfile: Codable, Sendable {
    public var displayName: String?
    /// Geburtstag als "yyyy-MM-dd", falls die API ihn liefert.
    public var birthday: String?
    public var sex: BiologicalSex

    public init(displayName: String? = nil, birthday: String? = nil, sex: BiologicalSex = .unspecified) {
        self.displayName = displayName
        self.birthday = birthday
        self.sex = sex
    }

    public var age: Int? {
        guard let birthday, let date = DayKey.date(from: birthday) else { return nil }
        let years = Calendar.current.dateComponents([.year], from: date, to: Date()).year
        return years
    }
}

// MARK: - Tagesdatensatz

/// Alle Metriken eines Kalendertags. Nächtliche Werte (HRV, Atemfrequenz, SpO2,
/// Temperatur) sind dem Tag des Aufwachens zugeordnet.
public struct DayRecord: Codable, Sendable {
    public var date: String // "yyyy-MM-dd"

    // Nächtliche Recovery-Metriken
    public var hrvRmssd: Double?          // ms, nächtlicher Mittelwert
    /// Alle HRV-Messfenster der Nacht in voller Auflösung. Optional, damit
    /// ältere days.json-Dateien ohne dieses Feld lesbar bleiben.
    public var hrvSamples: [HRVSample]?
    public var restingHR: Double?         // Schläge/min
    public var respiratoryRate: Double?   // Atemzüge/min
    public var spo2Avg: Double?           // %
    public var spo2Min: Double?           // %
    public var bodyTemp: Double?          // °C (Haut-/Körpertemperatur der Nacht)
    /// Cardio-Fitness / VO₂max (ml/kg/min) — von Google Health gemessener
    /// Tageswert (daily-vo2-max), falls verfügbar.
    public var vo2max: Double?

    // Aktivität
    public var steps: Int?
    /// Fehlt bei älteren Tagen und älteren days.json-Dateien.
    public var stepSamples: [StepSample]?
    public var sleepSessions: [SleepSession]
    public var workouts: [Workout]
    /// Intraday-Herzfrequenz, auf 1-Minuten-Auflösung reduziert.
    public var hrSamples: [HRSample]

    public var syncedAt: Date?
    /// Zeitpunkt des letzten Intraday-HF-Loads. Liegt er NACH dem Tagesende,
    /// ist der Tag vollständig und wird beim nächsten Sync übersprungen.
    public var hrSyncedAt: Date?
    /// Abfrageweg des letzten HF-Loads. Vor Version 2 fehlten Tage, die mehr als
    /// eine Woche zurücklagen, ganz oder teilweise; sie werden neu geladen.
    public var hrVersion: Int?
    public static let currentHRVersion = 2

    public init(date: String) {
        self.date = date
        self.sleepSessions = []
        self.workouts = []
        self.hrSamples = []
    }

    public var hasMeasurements: Bool {
        restingHR != nil || hrvRmssd != nil || respiratoryRate != nil || spo2Avg != nil || bodyTemp != nil
            || vo2max != nil || (steps ?? 0) > 0 || !sleepSessions.isEmpty || !workouts.isEmpty || !hrSamples.isEmpty
    }

    /// Wer höchstens so lange wach war, hat weitergeschlafen; danach ist es ein
    /// Nickerchen. Unter einer Stunde trennt Fitbit gar nicht erst.
    public static let maximumNightGap: TimeInterval = 2 * 3600

    /// Sessions ohne Doppelungen (zwei Quellen für denselben Schlaf), nach Beginn.
    public var countedSleep: [SleepSession] {
        guard sleepSessions.count > 1 else { return sleepSessions }
        var kept: [SleepSession] = []
        for session in sleepSessions.sorted(by: { ($0.minutesAsleep, $1.start) > ($1.minutesAsleep, $0.start) }) {
            let length = session.end.timeIntervalSince(session.start)
            let covered = kept.contains { other in
                min(session.end, other.end).timeIntervalSince(max(session.start, other.start)) > length / 2
            }
            if !covered { kept.append(session) }
        }
        return kept.sorted { $0.start < $1.start }
    }

    /// Alle Teile der Nacht: der längste Schlaf und was mit kurzer Wachzeit
    /// davor oder danach liegt, z. B. 1–6 und 7–10 Uhr.
    public var nightSleep: [SleepSession] {
        let all = countedSleep
        guard let main = all.indices.max(by: { all[$0].minutesAsleep < all[$1].minutesAsleep }) else { return [] }
        var first = main, last = main
        while first > 0, all[first].start.timeIntervalSince(all[first - 1].end) <= Self.maximumNightGap { first -= 1 }
        while last < all.count - 1, all[last + 1].start.timeIntervalSince(all[last].end) <= Self.maximumNightGap { last += 1 }
        return Array(all[first...last])
    }

    /// Hauptschlaf, bei unterbrochener Nacht alle Teile zusammengefasst.
    public var mainSleep: SleepSession? {
        let parts = nightSleep
        guard parts.count > 1, let main = parts.max(by: { $0.minutesAsleep < $1.minutesAsleep }) else { return parts.first }
        return SleepSession(
            id: main.id,
            start: parts[0].start,
            end: parts.map(\.end).max() ?? main.end,
            minutesAsleep: parts.reduce(0) { $0 + $1.minutesAsleep },
            minutesAwake: parts.reduce(0) { $0 + $1.minutesAwake },
            stages: parts.flatMap(\.stages)
        )
    }

    public var naps: [SleepSession] {
        let night = Set(nightSleep.map(\.id))
        return countedSleep.filter { !night.contains($0.id) }
    }

    /// Schlaf je Zeit im Bett; die Wachzeit zwischen zwei Teilen zählt nicht mit.
    public var nightEfficiency: Double? {
        let parts = nightSleep
        let inBed = parts.reduce(0) { $0 + $1.minutesInBed }
        guard inBed > 0 else { return nil }
        return min(100, parts.reduce(0) { $0 + $1.minutesAsleep } / inBed * 100)
    }

    public var totalSleepMinutes: Double {
        countedSleep.reduce(0) { $0 + $1.minutesAsleep }
    }

    /// Phasen über Nacht und Nickerchen. Schlaf ohne gemessene Phasen bleibt
    /// außen vor, solange es gemessene gibt.
    public var sleepStageMinutes: [SleepStage: Double] {
        let all = countedSleep
        let measured = all.filter { session in session.stages.contains { $0.stage == .deep || $0.stage == .rem } }
        var result: [SleepStage: Double] = [:]
        for span in (measured.isEmpty ? all : measured).flatMap(\.stages) { result[span.stage, default: 0] += span.minutes }
        return result
    }

    /// Verwirft Messwerte, die keine sein können (0, negativ, NaN, ±∞).
    public mutating func removeInvalidValues() {
        func valid(_ value: Double?) -> Double? {
            guard let value, value.isFinite, value > 0 else { return nil }
            return value
        }
        if let samples = hrvSamples {
            let usable = samples.filter { valid($0.rmssd) != nil }
            if usable.count < samples.count {
                hrvSamples = usable.isEmpty ? nil : usable
                hrvRmssd = usable.isEmpty ? nil : Stats.mean(usable.map(\.rmssd))
            }
        }
        hrvRmssd = valid(hrvRmssd)
        restingHR = valid(restingHR)
        respiratoryRate = valid(respiratoryRate)
        spo2Avg = valid(spo2Avg)
        spo2Min = valid(spo2Min)
        vo2max = valid(vo2max)
        // Kann eine Abweichung sein, also auch 0 oder negativ.
        if let temp = bodyTemp, !temp.isFinite { bodyTemp = nil }
    }
}
