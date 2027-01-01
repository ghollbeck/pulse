import Foundation

/// Unveränderlicher Stand aller Daten, die der Coach sehen darf. Entsteht
/// einmal je Frage auf dem MainActor. Wege und Standorte fehlen hier
/// absichtlich, ebenso Name und E-Mail.
public struct CoachSnapshot: Sendable {
    public struct Profile: Sendable {
        public var age: Int
        public var sex: BiologicalSex
        public var heightCm: Double
        public var weightKg: Double
        public var maxHR: Double
        public var maxHRIsManual: Bool
        public var baseSleepNeedMinutes: Double

        public init(age: Int, sex: BiologicalSex, heightCm: Double, weightKg: Double,
                    maxHR: Double, maxHRIsManual: Bool, baseSleepNeedMinutes: Double) {
            self.age = age
            self.sex = sex
            self.heightCm = heightCm
            self.weightKg = weightKg
            self.maxHR = maxHR
            self.maxHRIsManual = maxHRIsManual
            self.baseSleepNeedMinutes = baseSleepNeedMinutes
        }

        /// Beispielprofil für den Demo-Modus.
        public static let sample = Profile(
            age: 30, sex: .unspecified, heightCm: 175, weightKg: 75,
            maxHR: StrainConfig(age: 30).maxHR, maxHRIsManual: false, baseSleepNeedMinutes: 456
        )
    }

    public var days: [String: DayRecord]
    public var recovery: [String: RecoveryResult]
    public var sleep: [String: SleepAnalysis]
    public var strain: [String: StrainResult]
    public var ages: [String: AgeResult]
    public var journal: [String: JournalEntry]
    public var insights: [FactorInsight]
    public var vitals: [String: VitalsDay] = [:]
    /// Leer, wenn kein Kalender verbunden oder die Freigabe aus ist.
    public var events: [CalendarEvent] = []
    public var eventImpacts: [String: EventImpact] = [:]
    public var bedtime: BedtimeRecommendation?
    public var profile: Profile
    public var language: PulseLanguage
    public var isDemo: Bool
    public var lastSync: Date?
    public var now: Date

    public init(
        days: [String: DayRecord], recovery: [String: RecoveryResult], sleep: [String: SleepAnalysis],
        strain: [String: StrainResult], ages: [String: AgeResult], journal: [String: JournalEntry],
        insights: [FactorInsight], bedtime: BedtimeRecommendation?, profile: Profile,
        language: PulseLanguage, isDemo: Bool, lastSync: Date?, now: Date = Date()
    ) {
        self.days = days
        self.recovery = recovery
        self.sleep = sleep
        self.strain = strain
        self.ages = ages
        self.journal = journal
        self.insights = insights
        self.bedtime = bedtime
        self.profile = profile
        self.language = language
        self.isDemo = isDemo
        self.lastSync = lastSync
        self.now = now
    }

    public var today: String { DayKey.string(from: now) }

    public var strainConfig: StrainConfig {
        StrainConfig(age: profile.age, maxHROverride: profile.maxHRIsManual ? profile.maxHR : nil)
    }

    public func value(_ metric: CoachMetric, on key: String) -> Double? {
        let night = sleep[key].flatMap { $0.hasData ? $0 : nil }
        switch metric {
        case .recovery: return recovery[key].map { Double($0.score) }
        case .strain: return days[key] == nil || !hasActivity(key) ? nil : strain[key]?.strain
        case .sleepHours: return night.map { $0.sleptMinutes / 60 }
        case .sleepPerformance: return night?.performance
        case .sleepDebt: return night?.debtAfterMinutes
        case .sleepEfficiency: return night?.efficiency
        case .sleepConsistency: return night?.consistency
        case .deepSleep: return stage(.deep, night, key)
        case .remSleep: return stage(.rem, night, key)
        case .hrv: return days[key]?.hrvRmssd
        case .restingHR: return days[key]?.restingHR
        case .respiratoryRate: return days[key]?.respiratoryRate
        case .spo2: return days[key]?.spo2Avg
        case .skinTemperature: return days[key]?.bodyTemp
        case .vo2max: return days[key]?.vo2max
        case .steps: return days[key]?.steps.map(Double.init)
        case .pulseAge: return ages[key]?.pulseAge
        case .stress: return vitals[key]?.stress?.average
        case .bodyBatteryHigh: return vitals[key]?.bodyBattery.flatMap { $0.calibrating ? nil : $0.high }
        case .bodyBatteryLow: return vitals[key]?.bodyBattery.flatMap { $0.calibrating ? nil : $0.low }
        case .trainingReadiness: return vitals[key]?.readiness.map { Double($0.score) }
        case .sleepScore: return vitals[key]?.sleepScore.map { Double($0.score) }
        case .acuteLoad: return vitals[key]?.load?.acute
        case .loadRatio: return vitals[key]?.load?.ratio
        case .recoveryTime: return vitals[key]?.recoveryTime?.hours
        case .intensityMinutes: return vitals[key]?.intensity?.total
        }
    }

    /// Ohne Schlafphasen bucht die SleepEngine alles als leicht, 0 min Tiefschlaf
    /// wären dann erfunden.
    private func stage(_ stage: SleepStage, _ night: SleepAnalysis?, _ key: String) -> Double? {
        guard let night, days[key]?.mainSleep?.stages.contains(where: { $0.stage.isAsleep }) == true else { return nil }
        return night.stageMinutes[stage] ?? 0
    }

    private func hasActivity(_ key: String) -> Bool {
        guard let record = days[key] else { return false }
        return !record.hrSamples.isEmpty || !record.workouts.isEmpty || record.steps != nil
    }

    /// Ohne Minutenpuls ist Strain aus Workouts
    /// und Schritten geschätzt und nicht mit gemessenen Tagen vergleichbar.
    public func strainIsEstimated(_ key: String) -> Bool {
        hasActivity(key) && days[key]?.hrSamples.isEmpty == true
    }

    public func series(_ metric: CoachMetric, from start: String, to end: String) -> [(key: String, value: Double)] {
        DayKey.keys(from: start, to: end).compactMap { key in value(metric, on: key).map { (key, $0) } }
    }
}

/// Kennzahlen, die der Coach über Zeiträume auswerten kann.
public enum CoachMetric: String, CaseIterable, Sendable {
    case recovery, strain
    case sleepHours = "sleep_hours"
    case sleepPerformance = "sleep_performance"
    case sleepDebt = "sleep_debt_min"
    case sleepEfficiency = "sleep_efficiency"
    case sleepConsistency = "sleep_consistency"
    case deepSleep = "deep_sleep_min"
    case remSleep = "rem_sleep_min"
    case hrv
    case restingHR = "resting_hr"
    case respiratoryRate = "respiratory_rate"
    case spo2
    case skinTemperature = "skin_temp"
    case vo2max, steps
    case pulseAge = "pulse_age"
    case stress = "stress_avg"
    case bodyBatteryHigh = "body_battery_high"
    case bodyBatteryLow = "body_battery_low"
    case trainingReadiness = "training_readiness"
    case sleepScore = "sleep_score"
    case acuteLoad = "acute_load_7d"
    case loadRatio = "load_ratio"
    case recoveryTime = "recovery_time_h"
    case intensityMinutes = "intensity_minutes"

    public var unit: String {
        switch self {
        case .recovery: return "% (1-99)"
        case .strain: return "0-21"
        case .sleepHours: return "h"
        case .sleepPerformance, .sleepEfficiency, .sleepConsistency, .spo2: return "%"
        case .sleepDebt, .deepSleep, .remSleep: return "min"
        case .hrv: return "ms RMSSD"
        case .restingHR: return "bpm"
        case .respiratoryRate: return "breaths/min"
        case .skinTemperature: return "°C"
        case .vo2max: return "ml/kg/min"
        case .steps: return "steps"
        case .pulseAge: return "years"
        case .stress, .bodyBatteryHigh, .bodyBatteryLow, .trainingReadiness, .sleepScore: return "0-100"
        case .acuteLoad: return "points"
        case .loadRatio: return "ratio"
        case .recoveryTime: return "h"
        case .intensityMinutes: return "min, vigorous counted twice"
        }
    }

    public var digits: Int {
        switch self {
        case .skinTemperature, .sleepHours, .loadRatio: return 2
        case .strain, .respiratoryRate, .spo2, .vo2max, .pulseAge: return 1
        default: return 0
        }
    }

    public func label(_ language: PulseLanguage) -> String {
        let de = language == .de
        switch self {
        case .recovery: return "Recovery"
        case .strain: return de ? "Belastung" : "Strain"
        case .sleepHours: return de ? "Schlafdauer" : "Sleep duration"
        case .sleepPerformance: return de ? "Schlafperformance" : "Sleep performance"
        case .sleepDebt: return de ? "Schlafschuld" : "Sleep debt"
        case .sleepEfficiency: return de ? "Schlafeffizienz" : "Sleep efficiency"
        case .sleepConsistency: return de ? "Schlafkonstanz" : "Sleep consistency"
        case .deepSleep: return de ? "Tiefschlaf" : "Deep sleep"
        case .remSleep: return de ? "REM-Schlaf" : "REM sleep"
        case .hrv: return "HRV"
        case .restingHR: return de ? "Ruhepuls" : "Resting HR"
        case .respiratoryRate: return de ? "Atemfrequenz" : "Respiratory rate"
        case .spo2: return "SpO₂"
        case .skinTemperature: return de ? "Hauttemperatur" : "Skin temperature"
        case .vo2max: return "VO₂max"
        case .steps: return de ? "Schritte" : "Steps"
        case .pulseAge: return de ? "Pulse Alter" : "Pulse Age"
        case .stress: return "Stress"
        case .bodyBatteryHigh: return de ? "Energiereserve (Höchststand)" : "Energy Reserve (high)"
        case .bodyBatteryLow: return de ? "Energiereserve (Tiefststand)" : "Energy Reserve (low)"
        case .trainingReadiness: return de ? "Trainingsbereitschaft" : "Training Readiness"
        case .sleepScore: return "Sleep Score"
        case .acuteLoad: return de ? "Akute Belastung" : "Acute Load"
        case .loadRatio: return de ? "Belastungsverhältnis" : "Load ratio"
        case .recoveryTime: return de ? "Erholungszeit" : "Recovery Time"
        case .intensityMinutes: return de ? "Intensitätsminuten" : "Intensity Minutes"
        }
    }
}
