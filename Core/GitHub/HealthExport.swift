import CryptoKit
import Foundation

/// Berechnete Werte eines Tages, so wie die App sie anzeigt.
public struct ExportScores: Codable, Sendable, Equatable {
    public struct WorkoutStrain: Codable, Sendable, Equatable {
        public var id: String
        public var strain: Double
    }

    public var recovery: Int?
    public var recoveryCalibrating: Bool?
    public var strain: Double?
    /// true, wenn der Strain mangels Minutenpuls nur aus Workouts geschätzt ist.
    public var strainEstimated: Bool?
    public var strainZoneMinutes: [Double]?
    public var averageHeartRate: Double?
    public var peakHeartRate: Double?
    public var sleepPerformance: Double?
    public var sleepNeedMinutes: Double?
    public var sleepDebtMinutes: Double?
    public var sleepConsistency: Double?
    public var sleepEfficiency: Double?
    public var pulseAge: Double?
    public var fitnessAge: Double?
    public var workouts: [WorkoutStrain]?
    public var stressAverage: Double?
    public var bodyBatteryHigh: Double?
    public var bodyBatteryLow: Double?
    public var trainingReadiness: Int?
    public var sleepScore: Int?
    public var acuteLoad: Double?
    public var loadRatio: Double?
    public var recoveryTimeHours: Double?
    public var intensityMinutes: Double?

    public init(
        record: DayRecord, recovery: RecoveryResult?, strain: StrainResult?, sleep: SleepAnalysis?, age: AgeResult?,
        vitals: VitalsDay? = nil
    ) {
        stressAverage = rounded(vitals?.stress?.average, 0)
        if let battery = vitals?.bodyBattery, !battery.calibrating {
            bodyBatteryHigh = rounded(battery.high, 0)
            bodyBatteryLow = rounded(battery.low, 0)
        }
        trainingReadiness = vitals?.readiness?.score
        sleepScore = vitals?.sleepScore?.score
        acuteLoad = rounded(vitals?.load?.acute, 0)
        loadRatio = rounded(vitals?.load?.ratio, 2)
        recoveryTimeHours = rounded(vitals?.recoveryTime?.hours, 0)
        intensityMinutes = rounded(vitals?.intensity?.total, 0)
        self.recovery = recovery?.score
        recoveryCalibrating = recovery?.calibrating
        if let strain, !(record.hrSamples.isEmpty && record.workouts.isEmpty) {
            self.strain = rounded(strain.strain, 2)
            strainEstimated = record.hrSamples.isEmpty
            strainZoneMinutes = strain.zoneMinutes.map { rounded($0, 1) ?? 0 }
            averageHeartRate = rounded(strain.avgHR, 1)
            peakHeartRate = rounded(strain.peakHR, 1)
        }
        if let sleep, sleep.hasData {
            sleepPerformance = rounded(sleep.performance, 1)
            sleepNeedMinutes = rounded(sleep.needMinutes, 1)
            sleepDebtMinutes = rounded(sleep.debtAfterMinutes, 1)
            sleepConsistency = rounded(sleep.consistency, 1)
            sleepEfficiency = rounded(sleep.efficiency, 1)
        }
        pulseAge = rounded(age?.pulseAge, 1)
        fitnessAge = rounded(age?.fitnessAge, 1)
        let strains = record.workouts.compactMap { workout in
            rounded(workout.strain, 2).map { WorkoutStrain(id: workout.id, strain: $0) }
        }
        workouts = strains.isEmpty ? nil : strains
    }
}

/// Einstellungen, ohne die sich die berechneten Werte nicht nachvollziehen lassen.
public struct ExportSettings: Codable, Sendable, Equatable {
    public var age: Int
    public var sex: BiologicalSex
    public var maxHeartRate: Double
    public var baseSleepNeedMinutes: Double
    public var heightCm: Double?
    public var weightKg: Double?

    public init(
        age: Int, sex: BiologicalSex, maxHeartRate: Double, baseSleepNeedMinutes: Double,
        heightCm: Double? = nil, weightKg: Double? = nil
    ) {
        self.heightCm = heightCm
        self.weightKg = weightKg
        self.age = age
        self.sex = sex
        self.maxHeartRate = maxHeartRate
        self.baseSleepNeedMinutes = baseSleepNeedMinutes
    }
}

/// Momentaufnahme der App-Daten.
public struct ExportInput: Sendable {
    public var days: [String: DayRecord]
    public var scores: [String: ExportScores]
    /// Ab diesem Tag beruhen die Scores auf vollständigem Minutenpuls. Davor hat
    /// die App ihn gelöscht, dort gewinnen die Scores im Repository.
    public var scoresReliableFrom: String
    public var settings: ExportSettings
    public var isDemo: Bool
    public var timeZone: TimeZone
    /// Wege, Tageskurven, Journal und Termine, je nach Einstellung
    public var extras: [ExportExtra] = []

    public init(
        days: [String: DayRecord], scores: [String: ExportScores], scoresReliableFrom: String,
        settings: ExportSettings, isDemo: Bool, timeZone: TimeZone = .current
    ) {
        self.days = days
        self.scores = scores
        self.scoresReliableFrom = scoresReliableFrom
        self.settings = settings
        self.isDemo = isDemo
        self.timeZone = timeZone
    }
}

// MARK: - Tagesdatei

/// Inhalt von `data/days/YYYY/YYYY-MM-DD.json`.
struct DayDocument: Codable, Equatable {
    static let currentSchema = 1

    struct Daily: Codable, Equatable {
        var hrvRmssdMs: Double?
        var restingHeartRateBpm: Double?
        var respiratoryRatePerMin: Double?
        var spo2AvgPercent: Double?
        var spo2MinPercent: Double?
        var skinTemperatureCelsius: Double?
        var vo2maxMlPerKgMin: Double?
        var steps: Int?
    }

    struct Stage: Codable, Equatable {
        var stage: SleepStage
        var start: Date
        var end: Date
    }

    struct Sleep: Codable, Equatable {
        var id: String
        var start: Date
        var end: Date
        var isMainSleep: Bool
        var minutesAsleep: Double
        var minutesAwake: Double
        var stages: [Stage]
    }

    struct Exercise: Codable, Equatable {
        var id: String
        var name: String
        var start: Date
        var end: Date
        var averageHeartRateBpm: Double?
        var calories: Double?
    }

    struct HeartRate: Codable, Equatable {
        var t: Date
        var bpm: Double
    }

    struct Steps: Codable, Equatable {
        var t: Date
        var count: Double
    }

    struct HRV: Codable, Equatable {
        var t: Date
        var rmssdMs: Double
    }

    var schemaVersion = DayDocument.currentSchema
    var date: String
    var timeZone: String
    var daily: Daily
    var sleep: [Sleep]
    var workouts: [Exercise]
    var scores: ExportScores?
    var hrvSamples: [HRV]
    var heartRateSamples: [HeartRate]
    var stepSamples: [Steps]?

    static func path(_ key: String) -> String {
        "data/days/\(key.prefix(4))/\(key).json"
    }

    /// nil für Tage ganz ohne Messwerte (Uhr nicht getragen).
    init?(record: DayRecord, scores: ExportScores?, timeZone: String) {
        date = record.date
        self.timeZone = timeZone
        daily = Daily(
            hrvRmssdMs: rounded(record.hrvRmssd, 2),
            restingHeartRateBpm: rounded(record.restingHR, 1),
            respiratoryRatePerMin: rounded(record.respiratoryRate, 2),
            spo2AvgPercent: rounded(record.spo2Avg, 2),
            spo2MinPercent: rounded(record.spo2Min, 2),
            skinTemperatureCelsius: rounded(record.bodyTemp, 3),
            vo2maxMlPerKgMin: rounded(record.vo2max, 2),
            steps: record.steps
        )
        sleep = record.sleepSessions.map { session in
            Sleep(
                id: session.id, start: wholeSecond(session.start), end: wholeSecond(session.end),
                isMainSleep: session.isMainSleep,
                minutesAsleep: rounded(session.minutesAsleep, 1) ?? 0,
                minutesAwake: rounded(session.minutesAwake, 1) ?? 0,
                stages: session.stages.map {
                    Stage(stage: $0.stage, start: wholeSecond($0.start), end: wholeSecond($0.end))
                }
            )
        }
        workouts = record.workouts.map {
            Exercise(
                id: $0.id, name: $0.name, start: wholeSecond($0.start), end: wholeSecond($0.end),
                averageHeartRateBpm: rounded($0.averageHR, 1), calories: rounded($0.calories, 1)
            )
        }
        self.scores = scores
        hrvSamples = (record.hrvSamples ?? []).compactMap { sample in
            rounded(sample.rmssd, 2).map { HRV(t: wholeSecond(sample.t), rmssdMs: $0) }
        }
        heartRateSamples = record.hrSamples.compactMap { sample in
            rounded(sample.bpm, 1).map { HeartRate(t: wholeSecond(sample.t), bpm: $0) }
        }
        stepSamples = record.stepSamples.map { samples in samples.map { Steps(t: wholeSecond($0.t), count: $0.count) } }
        if daily == Daily(), sleep.isEmpty, workouts.isEmpty, hrvSamples.isEmpty, heartRateSamples.isEmpty {
            return nil
        }
    }

    /// Führt den lokalen Tag mit dem im Repository zusammen, ohne dort etwas zu
    /// verlieren: Lokale Werte gewinnen, was lokal fehlt (gelöschter Minutenpuls,
    /// eine fehlgeschlagene Metrik), bleibt aus dem Repository stehen.
    func merged(over remote: DayDocument, scoresReliable: Bool) -> DayDocument {
        var result = self
        result.daily.hrvRmssdMs = daily.hrvRmssdMs ?? remote.daily.hrvRmssdMs
        result.daily.restingHeartRateBpm = daily.restingHeartRateBpm ?? remote.daily.restingHeartRateBpm
        result.daily.respiratoryRatePerMin = daily.respiratoryRatePerMin ?? remote.daily.respiratoryRatePerMin
        result.daily.spo2AvgPercent = daily.spo2AvgPercent ?? remote.daily.spo2AvgPercent
        result.daily.spo2MinPercent = daily.spo2MinPercent ?? remote.daily.spo2MinPercent
        result.daily.skinTemperatureCelsius = daily.skinTemperatureCelsius ?? remote.daily.skinTemperatureCelsius
        result.daily.vo2maxMlPerKgMin = daily.vo2maxMlPerKgMin ?? remote.daily.vo2maxMlPerKgMin
        result.daily.steps = daily.steps ?? remote.daily.steps
        result.stepSamples = stepSamples ?? remote.stepSamples
        if sleep.isEmpty { result.sleep = remote.sleep }
        if workouts.isEmpty { result.workouts = remote.workouts }
        result.hrvSamples = Self.union(remote.hrvSamples, hrvSamples, time: \.t)
        result.heartRateSamples = Self.union(remote.heartRateSamples, heartRateSamples, time: \.t)

        // Aus lückenhaftem Puls gerechnete Scores wären zu niedrig. Ein paar
        // Minuten weniger sind normal, weil Google Tage nachträglich bereinigt.
        let pulseComplete = heartRateSamples.count * 10 >= remote.heartRateSamples.count * 9
        if let old = remote.scores, !(scoresReliable && pulseComplete) {
            result.scores = old
        }
        return result
    }

    private static func union<S>(_ remote: [S], _ local: [S], time: KeyPath<S, Date>) -> [S] {
        guard !remote.isEmpty else { return local }
        var byTime: [Date: S] = [:]
        for sample in remote { byTime[sample[keyPath: time]] = sample }
        for sample in local { byTime[sample[keyPath: time]] = sample }
        return byTime.values.sorted { $0[keyPath: time] < $1[keyPath: time] }
    }

    /// Prüfsumme des Inhalts. Die Zeitzone zählt nicht mit, sonst würde jede
    /// Reise alle Tage neu schreiben.
    func fingerprint(includingScores: Bool) -> String {
        var copy = self
        copy.timeZone = ""
        if !includingScores { copy.scores = nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        let data = (try? encoder.encode(copy)) ?? Data()
        return sha256(data)
    }

    // MARK: Kodierung

    func json() throws -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(identifier: timeZone) ?? .current
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(formatter.string(from: date))
        }
        return String(decoding: try encoder.encode(self), as: UTF8.self) + "\n"
    }

    static func decode(_ data: Data) -> DayDocument? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let document = try? decoder.decode(DayDocument.self, from: data),
              document.schemaVersion <= currentSchema else { return nil }
        return document
    }
}

// MARK: - Manifest

/// `data/manifest.json`: was zuletzt aus welchem lokalen Stand geschrieben wurde.
/// Es liegt im Repository statt auf dem iPhone. So stimmt es immer mit den
/// Dateien im selben Commit überein und übersteht eine Neuinstallation der App.
struct ExportManifest: Codable, Equatable {
    struct Day: Codable, Equatable {
        /// Prüfsumme des lokalen Tages beim letzten Upload.
        var source: String
        var heartRateSamples: Int
        var hrvSamples: Int
        var timeZone: String
    }

    struct Readme: Codable, Equatable {
        var path: String
        var sha256: String
    }

    var schemaVersion = DayDocument.currentSchema
    var updatedAt: Date?
    var readme: Readme?
    var settings: ExportSettings?
    var days: [String: Day] = [:]
    /// Weitere Dateien: Pfad → lokaler Stand beim letzten Upload
    var extras: [String: String]?

    static let path = "data/manifest.json"

    func json() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return String(decoding: try encoder.encode(self), as: UTF8.self) + "\n"
    }

    /// nil, wenn die Datei fehlt oder unlesbar ist: dann prüft der Upload jeden Tag einzeln.
    static func decode(_ data: Data?) throws -> ExportManifest? {
        guard let data else { return nil }
        struct Version: Decodable { let schemaVersion: Int }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let version = try? decoder.decode(Version.self, from: data), version.schemaVersion > DayDocument.currentSchema {
            throw GitHubError.newerSchema
        }
        return try? decoder.decode(ExportManifest.self, from: data)
    }
}

// MARK: - CSV

/// `data/daily.csv`: eine Zeile je Tag. Zeilen, die lokal fehlen, bleiben erhalten.
struct DailyCSV {
    static let path = "data/daily.csv"
    static let columns = [
        "date", "time_zone", "recovery", "strain", "strain_estimated", "sleep_performance", "sleep_need_min",
        "sleep_debt_min", "sleep_consistency", "sleep_efficiency", "pulse_age", "fitness_age",
        "hrv_rmssd_ms", "resting_hr_bpm", "respiratory_rate_per_min", "spo2_avg_pct", "spo2_min_pct",
        "skin_temp_c", "vo2max", "steps", "sleep_total_min", "sleep_nap_min", "main_sleep_start", "main_sleep_end",
        "deep_min", "rem_min", "light_min", "awake_min", "workouts", "workout_min", "avg_hr_bpm", "peak_hr_bpm",
        "hr_samples", "hrv_samples",
        "stress_avg", "body_battery_high", "body_battery_low", "training_readiness", "sleep_score",
        "acute_load", "load_ratio", "recovery_time_h", "intensity_min",
    ]

    private(set) var rows: [String: [String: String]] = [:]

    init(parsing data: Data?) {
        guard let data else { return }
        let lines = String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline).map { $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init) }
        guard let header = lines.first, let dateIndex = header.firstIndex(of: "date") else { return }
        for line in lines.dropFirst() where line.count == header.count {
            rows[line[dateIndex]] = Dictionary(zip(header, line), uniquingKeysWith: { first, _ in first })
        }
    }

    mutating func set(_ day: DayDocument) {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(identifier: day.timeZone) ?? .current
        // Dieselben Regeln wie in der App: Teile der Nacht zählen zusammen.
        var record = DayRecord(date: day.date)
        record.sleepSessions = day.sleep.map { session in
            SleepSession(
                id: session.id, start: session.start, end: session.end,
                minutesAsleep: session.minutesAsleep, minutesAwake: session.minutesAwake,
                stages: session.stages.map { StageSpan(stage: $0.stage, start: $0.start, end: $0.end) },
                isMainSleep: session.isMainSleep
            )
        }
        let main = record.mainSleep
        func stage(_ stage: SleepStage) -> Double? {
            guard let main, !main.stages.isEmpty else { return nil }
            return main.minutes(in: stage)
        }
        let asleep = record.totalSleepMinutes
        let workoutMinutes = day.workouts.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) / 60 }

        var row: [String: String] = ["date": day.date, "time_zone": day.timeZone]
        func put(_ column: String, _ value: Double?) {
            guard let value = rounded(value, 3) else { return }
            row[column] = value == value.rounded() && abs(value) < 1e9 ? String(Int(value)) : String(value)
        }
        put("recovery", day.scores?.recovery.map(Double.init))
        put("strain", day.scores?.strain)
        row["strain_estimated"] = day.scores?.strainEstimated.map { $0 ? "true" : "false" }
        put("sleep_performance", day.scores?.sleepPerformance)
        put("sleep_need_min", day.scores?.sleepNeedMinutes)
        put("sleep_debt_min", day.scores?.sleepDebtMinutes)
        put("sleep_consistency", day.scores?.sleepConsistency)
        put("sleep_efficiency", day.scores?.sleepEfficiency)
        put("pulse_age", day.scores?.pulseAge)
        put("fitness_age", day.scores?.fitnessAge)
        put("hrv_rmssd_ms", day.daily.hrvRmssdMs)
        put("resting_hr_bpm", day.daily.restingHeartRateBpm)
        put("respiratory_rate_per_min", day.daily.respiratoryRatePerMin)
        put("spo2_avg_pct", day.daily.spo2AvgPercent)
        put("spo2_min_pct", day.daily.spo2MinPercent)
        put("skin_temp_c", day.daily.skinTemperatureCelsius)
        put("vo2max", day.daily.vo2maxMlPerKgMin)
        put("steps", day.daily.steps.map(Double.init))
        put("sleep_total_min", main == nil ? nil : asleep)
        put("sleep_nap_min", main.map { asleep - $0.minutesAsleep })
        row["main_sleep_start"] = main.map { formatter.string(from: $0.start) }
        row["main_sleep_end"] = main.map { formatter.string(from: $0.end) }
        put("deep_min", stage(.deep))
        put("rem_min", stage(.rem))
        put("light_min", stage(.light))
        put("awake_min", main?.minutesAwake)
        put("workouts", Double(day.workouts.count))
        put("workout_min", workoutMinutes)
        put("avg_hr_bpm", day.scores?.averageHeartRate)
        put("peak_hr_bpm", day.scores?.peakHeartRate)
        put("hr_samples", Double(day.heartRateSamples.count))
        put("hrv_samples", Double(day.hrvSamples.count))
        put("stress_avg", day.scores?.stressAverage)
        put("body_battery_high", day.scores?.bodyBatteryHigh)
        put("body_battery_low", day.scores?.bodyBatteryLow)
        put("training_readiness", day.scores?.trainingReadiness.map(Double.init))
        put("sleep_score", day.scores?.sleepScore.map(Double.init))
        put("acute_load", day.scores?.acuteLoad)
        put("load_ratio", day.scores?.loadRatio)
        put("recovery_time_h", day.scores?.recoveryTimeHours)
        put("intensity_min", day.scores?.intensityMinutes)
        rows[day.date] = row
    }

    func text() -> String {
        let lines = rows.keys.sorted().map { key in
            Self.columns.map { rows[key]?[$0] ?? "" }.joined(separator: ",")
        }
        return ([Self.columns.joined(separator: ",")] + lines).joined(separator: "\n") + "\n"
    }
}

// MARK: - Helfer

func rounded(_ value: Double?, _ digits: Int) -> Double? {
    guard let value, value.isFinite else { return nil }
    let factor = pow(10, Double(digits))
    return (value * factor).rounded() / factor
}

/// Nach dem Sync tragen Zeiten Sekundenbruchteile, nach dem Laden aus days.json
/// nicht mehr. Abschneiden wie dort, sonst wechselt die Prüfsumme beim Neustart.
private func wholeSecond(_ date: Date) -> Date {
    Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
}

func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
