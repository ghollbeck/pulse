import Foundation

// MARK: - Ergebnisse

public struct HRVStatusResult: Sendable {
    /// Mittel der letzten 7 Nächte (ms).
    public let weekAverage: Double
    public let lastNight: Double?
    /// Persönlicher Normalbereich; nil, solange er sich noch bildet.
    public let range: ClosedRange<Double>?
    /// nil = kalibriert noch.
    public let status: HRVStatus?
    public let nights: Int
    public static let nightsNeeded = 21
}

public struct SleepScoreResult: Sendable {
    public enum Part: String, CaseIterable, Sendable { case duration, restorative, efficiency, calm }
    public let score: Int
    /// Teilwerte 0–100, nur soweit gemessen.
    public let parts: [(part: Part, score: Double)]
    public var band: SleepScoreBand { SleepScoreBand(score: score) }
}

public struct LoadResult: Sendable {
    /// Summe der Belastungspunkte über 7 Tage.
    public let acute: Double
    /// Auf 7 Tage bezogenes Mittel aus 28 Tagen; nil unter zwei Wochen Messung.
    public let chronic: Double?
    public let ratio: Double?
    public var band: LoadRatioBand? { ratio.map(LoadRatioBand.init) }
    public var optimalRange: ClosedRange<Double>? {
        chronic.map { ($0 * 0.8)...($0 * 1.45) }
    }
}

public struct RecoveryTimeResult: Sendable {
    public let readyAt: Date
    /// Bezugszeitpunkt des Tages: jetzt oder das Tagesende.
    public let reference: Date
    public let lastWorkout: Workout
    public static let maximumHours = 96.0

    /// Verbleibende Stunden zum Bezugszeitpunkt.
    public var hours: Double { hours(at: reference) }

    public func hours(at date: Date) -> Double {
        Stats.clamp(readyAt.timeIntervalSince(date) / 3600, 0, Self.maximumHours)
    }
}

public struct ReadinessFactor: Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case sleepScore, recoveryTime, hrvStatus, load, sleepHistory, stressHistory
    }
    public let kind: Kind
    /// 0–100, höher ist besser.
    public let score: Double
    /// Normalisiertes Gewicht.
    public let weight: Double
}

public struct ReadinessResult: Sendable {
    public let score: Int
    public let factors: [ReadinessFactor]
    public var band: ReadinessBand { ReadinessBand(score: score) }
}

public struct TrainingStatusResult: Sendable {
    public let status: TrainingStatus
    /// Änderung der VO2max gegenüber den zwei Wochen davor, in Prozent.
    public let vo2Change: Double
    public let ratio: Double
}

public struct IntensityMinutes: Sendable {
    public let moderate: Double
    public let vigorous: Double
    /// Intensive Minuten zählen doppelt.
    public var total: Double { moderate + 2 * vigorous }
    /// Summe seit Montag bis zu diesem Tag.
    public var weekTotal: Double = 0
    public static let weeklyGoal = 150.0
}

public struct VO2MaxResult: Sendable {
    public let value: Double
    public let estimated: Bool
    public let rating: VO2MaxRating
}

/// Alle Vitalwerte eines Tages. Fehlt die Grundlage, bleibt der Wert nil.
public struct VitalsDay: Sendable {
    public let dateKey: String
    public var curve: [VitalsCurvePoint] = []
    public var bodyBattery: BodyBatteryDay?
    public var stress: StressDay?
    public var hrvStatus: HRVStatusResult?
    public var sleepScore: SleepScoreResult?
    public var load: LoadResult?
    public var recoveryTime: RecoveryTimeResult?
    public var readiness: ReadinessResult?
    public var trainingStatus: TrainingStatusResult?
    public var intensity: IntensityMinutes?
    public var vo2max: VO2MaxResult?
    public var fitnessAge: Double?
}

public struct VitalsInputs {
    public var days: [String: DayRecord]
    public var sleep: [String: SleepAnalysis]
    public var strain: [String: StrainResult]
    public var recovery: [String: RecoveryResult]
    public var ages: [String: AgeResult]
    public var maxHR: Double
    public var age: Int
    public var sex: BiologicalSex
    public var now: Date

    public init(
        days: [String: DayRecord], sleep: [String: SleepAnalysis], strain: [String: StrainResult],
        recovery: [String: RecoveryResult], ages: [String: AgeResult],
        maxHR: Double, age: Int, sex: BiologicalSex, now: Date = Date()
    ) {
        self.days = days
        self.sleep = sleep
        self.strain = strain
        self.recovery = recovery
        self.ages = ages
        self.maxHR = maxHR
        self.age = age
        self.sex = sex
        self.now = now
    }
}

// MARK: - Engine

/// Pulse-Schätzungen der Werte, die Garmin Connect unter denselben Namen zeigt.
/// Garmins Algorithmen sind nicht öffentlich; hier stehen eigene, einfache Formeln
/// auf Basis der vorhandenen Engines.
public enum VitalsEngine {
    public static func compute(_ input: VitalsInputs) -> [String: VitalsDay] {
        guard let first = input.days.keys.min(), let last = input.days.keys.max() else { return [:] }
        // Einmal aufgelöste Kalendertage: DayKey rechnet über DateFormatter und
        // wäre in den Fenster-Schleifen zu teuer.
        let keys = DayKey.keys(from: first, to: last)
        guard !keys.isEmpty else { return [:] }
        let calendar = Calendar.current
        var starts = keys.compactMap { DayKey.date(from: $0) }
        guard starts.count == keys.count,
              let end = calendar.date(byAdding: .day, value: 1, to: starts[starts.count - 1]) else { return [:] }
        starts.append(end)
        let records = keys.map { input.days[$0] }

        let logHRV = records.map { record in positive(record?.hrvRmssd).map { log($0) } }
        let intradayInput = keys.indices.map { i in
            IntradayInput(
                start: starts[i], end: starts[i + 1], record: records[i],
                restingHR: restingHR(records, at: i), hrvZ: hrvZ(logHRV, at: i)
            )
        }
        let intraday = BodyBatteryEngine.run(days: intradayInput, maxHR: input.maxHR, now: input.now)

        let loads = keys.indices.map { i in dayLoad(records[i], input.strain[keys[i]], isPast: starts[i + 1] <= input.now) }
        let vo2 = records.map { positive($0?.vo2max) }
        let recoveryTimes = recoveryTimes(keys: keys, starts: starts, records: records, input: input)

        var days: [VitalsDay] = []
        days.reserveCapacity(keys.count)
        var weekMinutes = 0.0
        for i in keys.indices {
            let key = keys[i]
            var day = VitalsDay(dateKey: key)
            day.curve = intraday[i].curve
            day.stress = intraday[i].stress
            day.bodyBattery = intraday[i].battery
            day.hrvStatus = hrvStatus(logHRV, at: i, age: input.age)
            day.sleepScore = sleepScore(input.sleep[key], nightStress: intraday[i].sleepStress)

            let elapsed = Stats.clamp(input.now.timeIntervalSince(starts[i]) / starts[i + 1].timeIntervalSince(starts[i]), 0, 1)
            day.load = load(loads, at: i, elapsed: elapsed)
            day.recoveryTime = recoveryTimes[i]

            if calendar.component(.weekday, from: starts[i]) == 2 { weekMinutes = 0 }
            if var minutes = intensity(records[i], input.strain[key]) {
                weekMinutes += minutes.total
                minutes.weekTotal = weekMinutes
                day.intensity = minutes
            }

            let ageResult = input.ages[key]
            if let value = vo2[max(0, i - 29)...i].last(where: { $0 != nil }) ?? nil {
                day.vo2max = VO2MaxResult(value: value, estimated: false, rating: VO2MaxRating(value, age: input.age, sex: input.sex))
            } else if let value = positive(ageResult?.vo2max) {
                day.vo2max = VO2MaxResult(
                    value: value, estimated: ageResult?.vo2maxEstimated ?? true,
                    rating: VO2MaxRating(value, age: input.age, sex: input.sex)
                )
            }
            day.fitnessAge = positive(ageResult?.fitnessAge)
            day.trainingStatus = trainingStatus(vo2, at: i, ratio: day.load?.ratio, hrv: day.hrvStatus)
            day.readiness = readiness(
                today: day,
                previous: days.suffix(3).map { $0 }
            )
            days.append(day)
        }
        return Dictionary(uniqueKeysWithValues: zip(keys, days)).filter { input.days[$0.key] != nil }
    }

    // MARK: Bausteine

    static func positive(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }

    /// Ruhepuls des Tages, sonst der letzte aus den zwei Wochen davor.
    private static func restingHR(_ records: [DayRecord?], at i: Int) -> Double? {
        for j in stride(from: i, through: max(0, i - 14), by: -1) {
            if let value = positive(records[j]?.restingHR), (30...120).contains(value) { return value }
        }
        return nil
    }

    private static func hrvZ(_ logs: [Double?], at i: Int) -> Double? {
        guard let today = logs[i], i > 0,
              let baseline = Stats.baseline(logs[max(0, i - 30)..<i].compactMap { $0 }),
              baseline.isReliable else { return nil }
        return Stats.clamp(baseline.z(today, minSD: 0.05), -3, 3)
    }

    /// 7-Tage-Mittel gegen den Normalbereich aus bis zu 60 Nächten.
    static func hrvStatus(_ logs: [Double?], at i: Int, age: Int) -> HRVStatusResult? {
        let week = logs[max(0, i - 6)...i].compactMap { $0 }
        guard week.count >= 4 else { return nil }
        let average = Stats.mean(week.map { exp($0) })
        let nights = logs[max(0, i - 59)...i].compactMap { $0 }
        let result = { (range: ClosedRange<Double>?, status: HRVStatus?) in
            HRVStatusResult(weekAverage: average, lastNight: logs[i].map { exp($0) }, range: range, status: status, nights: nights.count)
        }
        guard nights.count >= HRVStatusResult.nightsNeeded, let baseline = Stats.baseline(nights) else {
            return result(nil, nil)
        }
        // Ein Wochenmittel streut weniger als einzelne Nächte, daher ein engeres Band.
        let half = Stats.clamp(baseline.sd * 0.75, 0.05, 0.25)
        let range = exp(baseline.mean - half)...exp(baseline.mean + half)
        let reference = max(12, AgeNorms.interpolate(AgeNorms.rmssdRef, at: Double(age)))
        let status: HRVStatus
        if exp(baseline.mean) < reference * 0.45 {
            status = .poor
        } else if range.contains(average) {
            status = .balanced
        } else if average < exp(baseline.mean - 2 * half) {
            status = .low
        } else {
            status = .unbalanced
        }
        return result(status == .poor ? nil : range, status)
    }

    static func sleepScore(_ sleep: SleepAnalysis?, nightStress: Double?) -> SleepScoreResult? {
        guard let sleep, sleep.hasData, sleep.performance.isFinite else { return nil }
        var parts: [(part: SleepScoreResult.Part, score: Double, weight: Double)] = [
            (.duration, Stats.clamp(sleep.performance, 0, 100), 0.5),
        ]
        // Ohne Phasen trägt die Analyse alles als „leicht“ ein, das ist kein Messwert.
        let restorative = sleep.restorativeMinutes
        let asleep = restorative + (sleep.stageMinutes[.light] ?? 0)
        if restorative > 0, asleep > 0 {
            parts.append((.restorative, scale(restorative / asleep, 0.15, 0.42), 0.25))
        }
        if let efficiency = sleep.efficiency, efficiency.isFinite {
            parts.append((.efficiency, scale(efficiency, 75, 95), 0.15))
        }
        if let nightStress, nightStress.isFinite {
            parts.append((.calm, 100 - scale(nightStress, 10, 45), 0.10))
        }
        let weight = parts.reduce(0) { $0 + $1.weight }
        let score = parts.reduce(0) { $0 + $1.score * $1.weight } / weight
        guard score.isFinite else { return nil }
        return SleepScoreResult(score: Int(Stats.clamp(score, 0, 100).rounded()), parts: parts.map { ($0.part, $0.score) })
    }

    /// Nur Tage mit Minutenpuls zählen: der Ersatzwert aus Schritten liegt auf einer
    /// anderen Skala und würde das Verhältnis verfälschen.
    private static func dayLoad(_ record: DayRecord?, _ strain: StrainResult?, isPast: Bool) -> Double? {
        guard let record, !record.hrSamples.isEmpty, let strain, strain.rawLoad.isFinite,
              !isPast || strain.trackedMinutes >= 240 else { return nil }
        return max(0, strain.rawLoad)
    }

    /// Gleitende 7- und 28-Tage-Fenster. Der laufende Tag zählt anteilig, dafür
    /// zählt der älteste Tag noch zum Rest mit; sonst fiele die Last jeden Morgen.
    static func load(_ loads: [Double?], at i: Int, elapsed: Double) -> LoadResult? {
        guard loads[i] != nil else { return nil }
        func dailyMean(_ window: Int) -> (mean: Double, weight: Double) {
            var sum = 0.0
            var weight = 0.0
            for age in 0...window where i - age >= 0 {
                guard let load = loads[i - age] else { continue }
                let w = age == 0 ? elapsed : (age == window ? 1 - elapsed : 1)
                // Die Punkte von heute sind schon anteilig, nur der Nenner nicht.
                sum += age == 0 ? load : load * w
                weight += w
            }
            return (weight > 0 ? sum / weight : 0, weight)
        }
        let week = dailyMean(7)
        guard week.weight >= 4 else { return nil }
        let month = dailyMean(28)
        let chronic = month.weight >= 13 ? month.mean * 7 : nil
        // Ohne nennenswerte Grundlast ist ein Verhältnis bedeutungslos.
        let ratio = chronic.flatMap { $0 >= 70 ? week.mean * 7 / $0 : nil }
        return LoadResult(acute: week.mean * 7, chronic: chronic, ratio: ratio)
    }

    /// Erholungsstunden einer Einheit: 8 → 17 h, 12 → 31 h, 16 → 48 h, 21 → 72 h.
    static func recoveryHours(strain: Double, recovery: Int?) -> Double {
        guard strain.isFinite, strain >= 3 else { return 0 }
        let factor: Double
        switch recovery {
        case .some(67...): factor = 0.9
        case .some(..<34): factor = 1.2
        default: factor = 1
        }
        return 72 * pow(min(strain, 21) / 21, 1.5) * factor
    }

    private static func recoveryTimes(
        keys: [String], starts: [Date], records: [DayRecord?], input: VitalsInputs
    ) -> [RecoveryTimeResult?] {
        var readyAt = Date.distantPast
        var last: Workout?
        return keys.indices.map { i in
            let reference = min(starts[i + 1], input.now)
            for workout in (records[i]?.workouts ?? []).sorted(by: { $0.end < $1.end }) {
                guard let strain = workout.strain, strain.isFinite, workout.end > workout.start, workout.end <= input.now else { continue }
                let hours = recoveryHours(strain: strain, recovery: input.recovery[keys[i]]?.score)
                readyAt = min(
                    max(readyAt, workout.end).addingTimeInterval(hours * 3600),
                    workout.end.addingTimeInterval(RecoveryTimeResult.maximumHours * 3600)
                )
                last = workout
            }
            // Wer keine Einheiten aufzeichnet, bekommt keinen Wert statt „erholt“.
            guard let last, reference.timeIntervalSince(last.end) < 28 * 86400 else { return nil }
            return RecoveryTimeResult(readyAt: readyAt, reference: reference, lastWorkout: last)
        }
    }

    /// Mäßig = 45–60 % der Herzfrequenzreserve, intensiv ab 60 % (Zonen der StrainEngine).
    private static func intensity(_ record: DayRecord?, _ strain: StrainResult?) -> IntensityMinutes? {
        guard let record, let zones = strain?.zoneMinutes, zones.count >= 4,
              !record.hrSamples.isEmpty || record.workouts.contains(where: { $0.averageHR != nil }) else { return nil }
        let vigorous = zones[3...].reduce(0, +)
        guard zones[2].isFinite, vigorous.isFinite else { return nil }
        return IntensityMinutes(moderate: zones[2], vigorous: vigorous)
    }

    static func trainingStatus(_ vo2: [Double?], at i: Int, ratio: Double?, hrv: HRVStatusResult?) -> TrainingStatusResult? {
        guard let ratio, i >= 14 else { return nil }
        let recent = vo2[(i - 13)...i].compactMap { $0 }
        let before = vo2[max(0, i - 27)...(i - 14)].compactMap { $0 }
        guard recent.count >= 3, before.count >= 3 else { return nil }
        let change = (Stats.mean(recent) / Stats.mean(before) - 1) * 100
        guard change.isFinite else { return nil }
        let rising = change >= 1
        let falling = change <= -1
        let hrvDown = hrv?.status == .low || hrv?.status == .poor
            || (hrv?.status == .unbalanced && (hrv?.range).map { (hrv?.weekAverage ?? 0) < $0.lowerBound } == true)

        let status: TrainingStatus
        switch LoadRatioBand(ratio) {
        case .veryHigh: status = .overreaching
        case .high where hrvDown: status = .overreaching
        case .low:
            if falling || ratio < 0.5 {
                status = .detraining
            } else {
                status = rising ? .peaking : .recovery
            }
        default:
            if hrvDown {
                status = .strained
            } else {
                status = rising ? .productive : (falling ? .unproductive : .maintaining)
            }
        }
        return TrainingStatusResult(status: status, vo2Change: change, ratio: ratio)
    }

    // MARK: Trainingsbereitschaft

    static func readiness(today: VitalsDay, previous: [VitalsDay]) -> ReadinessResult? {
        var raw: [(kind: ReadinessFactor.Kind, score: Double, weight: Double)] = []
        if let sleep = today.sleepScore { raw.append((.sleepScore, Double(sleep.score), 0.25)) }
        if let time = today.recoveryTime {
            raw.append((.recoveryTime, interpolate(time.hours, [(0, 100), (24, 70), (48, 40), (72, 15), (96, 0)]), 0.25))
        }
        if let hrv = today.hrvStatus, let status = hrv.status {
            let score: Double
            switch status {
            case .balanced: score = 100
            case .unbalanced: score = hrv.range.map { hrv.weekAverage > $0.upperBound } == true ? 75 : 55
            case .low: score = 25
            case .poor: score = 15
            }
            raw.append((.hrvStatus, score, 0.15))
        }
        if let ratio = today.load?.ratio {
            raw.append((.load, interpolate(ratio, [(0, 85), (0.8, 100), (1.4, 100), (1.5, 75), (2, 35), (2.5, 10)]), 0.15))
        }
        let nights = previous.compactMap { $0.sleepScore?.score }.map(Double.init)
        if !nights.isEmpty { raw.append((.sleepHistory, Stats.mean(nights), 0.10)) }
        let stress = previous.compactMap { $0.stress?.average }
        if !stress.isEmpty { raw.append((.stressHistory, 100 - scale(Stats.mean(stress), 20, 70), 0.10)) }

        // Ohne letzte Nacht oder HRV sagt der Rest nichts über den heutigen Tag.
        let weight = raw.reduce(0) { $0 + $1.weight }
        guard weight >= 0.5, raw.contains(where: { $0.kind == .sleepScore || $0.kind == .hrvStatus }) else { return nil }
        var score = raw.reduce(0) { $0 + $1.score * $1.weight } / weight
        // Schlechter Schlaf oder frische Belastung lassen sich nicht wegmitteln.
        for factor in raw where factor.kind == .sleepScore || factor.kind == .recoveryTime {
            score = min(score, 45 + 0.6 * factor.score)
        }
        guard score.isFinite else { return nil }
        return ReadinessResult(
            score: Int(Stats.clamp(score, 1, 100).rounded()),
            factors: raw.map { ReadinessFactor(kind: $0.kind, score: $0.score, weight: $0.weight / weight) }
        )
    }

    // MARK: Helfer

    /// Lineare Abbildung von `low`…`high` auf 0…100.
    static func scale(_ value: Double, _ low: Double, _ high: Double) -> Double {
        Stats.clamp((value - low) / (high - low) * 100, 0, 100)
    }

    static func interpolate(_ x: Double, _ points: [(x: Double, y: Double)]) -> Double {
        guard let first = points.first, let last = points.last else { return 0 }
        if x <= first.x { return first.y }
        for (a, b) in zip(points, points.dropFirst()) where x <= b.x {
            return a.y + (x - a.x) / (b.x - a.x) * (b.y - a.y)
        }
        return last.y
    }
}
