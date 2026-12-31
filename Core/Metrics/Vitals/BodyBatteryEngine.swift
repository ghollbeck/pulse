import Foundation

public enum VitalsActivityState: String, Sendable {
    case asleep, awake, active
}

/// Ein 5-Minuten-Abschnitt des Tages.
public struct VitalsCurvePoint: Sendable, Hashable {
    public let t: Date
    /// nil bei Aktivität: erhöhter Puls ist dann Belastung, kein Stress.
    public let stress: Double?
    public let battery: Double
    public let state: VitalsActivityState
}

public struct StressDay: Sendable {
    /// Tagesmittel; nil unter vier Stunden auswertbarer Messung.
    public let average: Double?
    public let latest: Double?
    /// Minuten je Stufe (Index = StressBand.rawValue).
    public let bandMinutes: [Double]
    public let activeMinutes: Double

    public var scoredMinutes: Double { bandMinutes.reduce(0, +) }
}

public struct BodyBatteryDay: Sendable {
    /// Letzter Stand des Tages (heute: jetzt).
    public let latest: Double
    public let high: Double
    public let low: Double
    public let charged: Double
    public let drained: Double
    /// Stand beim Aufwachen aus dem Hauptschlaf.
    public let atWake: Double?
    /// Der Startwert ist unbekannt; nach zwei Tagen spielt er keine Rolle mehr.
    public let calibrating: Bool
}

struct IntradayVitals {
    var curve: [VitalsCurvePoint] = []
    var stress: StressDay?
    var battery: BodyBatteryDay?
    /// Mittlerer Stress im Hauptschlaf.
    var sleepStress: Double?
}

/// Tagesdaten für den Durchlauf, Index = Kalendertag ab dem ersten Datensatz.
struct IntradayInput {
    var start: Date
    var end: Date
    var record: DayRecord?
    var restingHR: Double?
    /// Nächtliche HRV gegenüber der Baseline in Standardabweichungen.
    var hrvZ: Double?
}

/// Stress und Body Battery aus dem Minutenpuls, in einem Durchlauf über alle Tage.
///
/// Es gibt keine HRV am Tag. Stress ist deshalb der Puls über dem Ruhepuls,
/// solange weder ein Workout noch Schritte noch ein Puls im Aktivitätsbereich
/// vorliegen, leicht verschoben durch die HRV der Nacht.
public enum BodyBatteryEngine {
    static let bucket: TimeInterval = 300
    /// Ab diesem Anteil der Herzfrequenzreserve gilt Aktivität statt Stress.
    static let activeFraction = 0.32
    /// Sind Schritte bekannt, darf der Puls im Sitzen höher steigen und bleibt Stress.
    static let activeFractionWithSteps = 0.42
    /// Schritte in 5 Minuten, ab denen Gehen den Puls erklärt.
    static let walkingSteps = 120.0
    /// Nach so vielen Schritten bleibt der Puls auch im nächsten Abschnitt erhöht.
    static let briskSteps = 250.0
    /// Stützstellen: Anteil der Reserve → Stress. An echten Tagen abgestimmt:
    /// unten gleichmäßig, oben flacher, damit 100 die Ausnahme bleibt.
    static let stressCurve: [(fraction: Double, value: Double)] = [(0, 0), (0.17, 53), (0.32, 80), (0.45, 100)]
    static let cooldown: TimeInterval = 10 * 60
    static let minimumStressMinutes = 240.0
    static let calibration: TimeInterval = 48 * 3600
    /// So lange ohne Messung gilt der alte Ladestand nicht mehr.
    static let maximumGap: TimeInterval = 12 * 3600

    /// Stress 0–100 aus dem Anteil der Herzfrequenzreserve.
    public static func stress(reserveFraction: Double, hrvZ: Double? = nil) -> Double? {
        guard reserveFraction.isFinite else { return nil }
        let shift = Stats.clamp(-(finite(hrvZ) ?? 0) * 4, -8, 8)
        return Stats.clamp(curveValue(max(0, reserveFraction)) + shift, 0, 100)
    }

    private static func curveValue(_ fraction: Double) -> Double {
        for (a, b) in zip(stressCurve, stressCurve.dropFirst()) where fraction <= b.fraction {
            return a.value + (b.value - a.value) * (fraction - a.fraction) / (b.fraction - a.fraction)
        }
        return 100
    }

    /// Änderung pro Stunde im wachen Zustand: sehr ruhige Phasen laden leicht.
    static func awakeRate(stress: Double) -> Double {
        if stress <= 20 { return 2 * (1 - stress / 20) }
        if stress <= 50 { return -(stress - 20) * 0.11 }
        return -3.3 - (stress - 50) * 0.11
    }

    static func activeRate(reserveFraction: Double) -> Double {
        let weight = StrainEngine.zoneIndex(for: reserveFraction).map { StrainEngine.zoneWeights[$0] } ?? 0
        return -(2.5 + 2.5 * weight)
    }

    static func sleepRate(stress: Double, stage: SleepStage, factor: Double, level: Double) -> Double {
        let depth: Double
        switch stage {
        case .deep: depth = 1.2
        case .rem: depth = 1.0
        case .light, .unknown: depth = 0.95
        case .awake: depth = 0.2
        }
        let calm = Stats.clamp(1 - stress / 60, 0.1, 1)
        // Je voller, desto langsamer.
        let headroom = Stats.clamp((105 - level) / 35, 0.2, 1)
        return 11 * depth * calm * factor * headroom
    }

    private struct Sleep {
        let start: Date
        let end: Date
        let stages: [StageSpan]
        let day: Int
        let isMain: Bool
        /// Endgültiges Aufwachen, auch wenn die Nacht aus zwei Teilen besteht.
        let nightEnd: Date
        let factor: Double
    }

    static func run(days: [IntradayInput], maxHR: Double, now: Date) -> [IntradayVitals] {
        var result = Array(repeating: IntradayVitals(), count: days.count)
        guard maxHR.isFinite else { return result }

        var sleeps: [Sleep] = []
        var workouts: [(start: Date, end: Date)] = []
        for (index, day) in days.enumerated() {
            guard let record = day.record else { continue }
            let night = record.nightSleep
            let nightIDs = Set(night.map(\.id))
            let nightEnd = night.map(\.end).max()
            let factor = Stats.clamp(1 + 0.1 * (finite(day.hrvZ) ?? 0), 0.7, 1.2)
            for session in record.countedSleep where session.end > session.start {
                sleeps.append(Sleep(
                    start: session.start, end: session.end,
                    stages: session.stages.sorted { $0.start < $1.start },
                    day: index, isMain: nightIDs.contains(session.id), nightEnd: nightEnd ?? session.end, factor: factor
                ))
            }
            for workout in record.workouts where workout.end > workout.start {
                workouts.append((workout.start, workout.end.addingTimeInterval(cooldown)))
            }
        }
        sleeps.sort { $0.start < $1.start }
        workouts.sort { $0.start < $1.start }

        var sleepStress = Array(repeating: (sum: 0.0, count: 0), count: days.count)
        var sleepIndex = 0
        var stageIndex = 0
        var workoutIndex = 0
        var level = 50.0
        var gap = maximumGap
        var calibratedFrom = Date.distantFuture
        let hours = bucket / 3600

        for (index, day) in days.enumerated() {
            let slots = max(0, Int((day.end.timeIntervalSince(day.start) / bucket).rounded(.up)))
            var sums = [Double](repeating: 0, count: slots)
            var counts = [Int](repeating: 0, count: slots)
            var lastSlot = -1
            var reserve = 0.0
            var steps = [Double](repeating: 0, count: slots)
            for sample in day.record?.stepSamples ?? [] where sample.count.isFinite {
                let offset = sample.t.timeIntervalSince(day.start) / bucket
                if offset >= 0, offset < Double(slots) { steps[Int(offset)] += sample.count }
            }
            let activeLimit = day.record?.stepSamples == nil ? activeFraction : activeFractionWithSteps
            if let rhr = day.restingHR, maxHR > rhr + 20, let samples = day.record?.hrSamples {
                reserve = maxHR - rhr
                for sample in samples {
                    guard sample.bpm.isFinite, sample.bpm >= 25, sample.bpm <= 240, sample.t <= now else { continue }
                    let offset = sample.t.timeIntervalSince(day.start) / bucket
                    guard offset >= 0, offset < Double(slots) else { continue }
                    let slot = Int(offset)
                    sums[slot] += sample.bpm
                    counts[slot] += 1
                    if slot > lastSlot { lastSlot = slot }
                }
            }
            guard lastSlot >= 0, let rhr = day.restingHR else {
                gap += day.end.timeIntervalSince(day.start)
                continue
            }

            // Der letzte Tag endet mit der letzten Messung, sonst zählt der ganze Tag.
            let limit = day.end > now ? lastSlot + 1 : slots
            var curve: [VitalsCurvePoint] = []
            curve.reserveCapacity(limit)
            var bands = [Double](repeating: 0, count: StressBand.allCases.count)
            var stressSum = 0.0
            var latestStress: Double?
            var activeMinutes = 0.0
            var high = -Double.infinity
            var low = Double.infinity
            var charged = 0.0
            var drained = 0.0
            var atWake: Double?
            var wakeTime: Date?

            for slot in 0..<limit {
                let t = day.start.addingTimeInterval(Double(slot) * bucket)
                while sleepIndex < sleeps.count, sleeps[sleepIndex].end <= t {
                    sleepIndex += 1
                    stageIndex = 0
                }
                while workoutIndex < workouts.count, workouts[workoutIndex].end <= t { workoutIndex += 1 }
                let sleep = sleepIndex < sleeps.count && sleeps[sleepIndex].start <= t ? sleeps[sleepIndex] : nil
                if let sleep, sleep.isMain, sleep.day == index { wakeTime = sleep.nightEnd }

                let measured = counts[slot] > 0
                if measured {
                    if gap >= maximumGap {
                        level = 50
                        calibratedFrom = t.addingTimeInterval(calibration)
                    }
                    gap = 0
                } else if sleep == nil {
                    // Uhr abgelegt: Stand halten statt raten.
                    gap += bucket
                    continue
                }

                let fraction = measured ? (sums[slot] / Double(counts[slot]) - rhr) / reserve : 0.03
                var stressValue: Double?
                let state: VitalsActivityState
                let rate: Double
                if let sleep {
                    state = .asleep
                    while stageIndex < sleep.stages.count, sleep.stages[stageIndex].end <= t { stageIndex += 1 }
                    let stage = stageIndex < sleep.stages.count && sleep.stages[stageIndex].start <= t
                        ? sleep.stages[stageIndex].stage : .unknown
                    let value = stress(reserveFraction: fraction, hrvZ: day.hrvZ) ?? 0
                    stressValue = value
                    rate = sleepRate(stress: value, stage: stage, factor: sleep.factor, level: level)
                    if measured, sleep.isMain {
                        sleepStress[sleep.day].sum += value
                        sleepStress[sleep.day].count += 1
                    }
                } else if fraction >= activeLimit
                    || steps[slot] >= walkingSteps || (slot > 0 && steps[slot - 1] >= briskSteps)
                    || (workoutIndex < workouts.count && workouts[workoutIndex].start <= t) {
                    state = .active
                    rate = activeRate(reserveFraction: fraction)
                    activeMinutes += bucket / 60
                } else {
                    state = .awake
                    let value = stress(reserveFraction: fraction, hrvZ: day.hrvZ) ?? 0
                    stressValue = value
                    rate = awakeRate(stress: value)
                }

                let next = Stats.clamp(level + rate * hours, 5, 100)
                if next > level { charged += next - level } else { drained += level - next }
                level = next
                guard measured else { continue }

                if let stressValue {
                    bands[StressBand(stressValue).rawValue] += bucket / 60
                    stressSum += stressValue
                    latestStress = stressValue
                }
                high = max(high, level)
                low = min(low, level)
                if atWake == nil, let wakeTime, t >= wakeTime { atWake = level }
                curve.append(VitalsCurvePoint(t: t, stress: stressValue, battery: level, state: state))
            }

            result[index].curve = curve
            guard let last = curve.last else { continue }
            let scored = bands.reduce(0, +)
            result[index].stress = StressDay(
                average: scored >= minimumStressMinutes ? stressSum / (scored / (bucket / 60)) : nil,
                latest: latestStress,
                bandMinutes: bands,
                activeMinutes: activeMinutes
            )
            // Unter einer Stunde Messung ist der Tag zu dünn für einen Ladestand.
            if curve.count >= 12 {
                result[index].battery = BodyBatteryDay(
                    latest: last.battery, high: high, low: low,
                    charged: charged, drained: drained,
                    atWake: atWake,
                    calibrating: last.t < calibratedFrom
                )
            }
        }

        for index in result.indices where sleepStress[index].count >= 12 {
            result[index].sleepStress = sleepStress[index].sum / Double(sleepStress[index].count)
        }
        return result
    }

    private static func finite(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return value
    }
}
