import Foundation

public enum WeeklyMetric: String, CaseIterable, Sendable {
    case sleep, bodyBattery, recovery, stress, load, intensity, steps, restingHR, hrv

    /// Nur wo die Richtung eindeutig ist; mehr Last ist weder gut noch schlecht.
    public var higherIsBetter: Bool? {
        switch self {
        case .sleep, .bodyBattery, .recovery, .intensity, .steps, .hrv: return true
        case .stress, .restingHR: return false
        case .load: return nil
        }
    }

    /// Kleinere Unterschiede gelten als gleich geblieben.
    func threshold(previous: Double) -> Double {
        switch self {
        case .sleep: return 15
        case .bodyBattery, .stress: return 4
        case .recovery: return 5
        case .restingHR: return 1
        case .hrv: return max(2, previous * 0.05)
        case .intensity: return max(4, previous * 0.15)
        case .load, .steps: return max(1, previous * 0.10)
        }
    }
}

public struct WeeklyRow: Sendable, Identifiable {
    public enum Trend: Sendable { case up, down, steady }
    public let metric: WeeklyMetric
    /// Tagesmittel dieser Woche; nil bei weniger als vier Messtagen.
    public let current: Double?
    public let previous: Double?

    public var id: String { metric.rawValue }
    public var delta: Double? {
        guard let current, let previous else { return nil }
        return current - previous
    }
    public var trend: Trend? {
        guard let delta, let previous else { return nil }
        if abs(delta) < metric.threshold(previous: previous) { return .steady }
        return delta > 0 ? .up : .down
    }
    /// true = besser, false = schlechter, nil = neutral oder unverändert.
    public var improved: Bool? {
        guard let trend, trend != .steady, let higher = metric.higherIsBetter else { return nil }
        return (trend == .up) == higher
    }
}

/// Aussage der Woche; der Text dazu steht in der UI.
public enum WeeklyTakeaway: Sendable, Equatable {
    case notEnoughData
    case noComparison
    case overloaded
    case shortSleep(minutes: Double)
    case moreStress
    case strained
    case freshened
    case fitter
    case lessActive
    case improving
    case steady
    case mixed
}

public struct WeeklySummary: Sendable {
    public let rows: [WeeklyRow]
    public let takeaway: WeeklyTakeaway
    public let firstKey: String
    public let lastKey: String

    public func row(_ metric: WeeklyMetric) -> WeeklyRow? { rows.first { $0.metric == metric } }
}

/// Sieben volle Tage gegen die sieben davor. Der laufende Tag zählt nicht mit,
/// sonst sähe jede Woche morgens nach weniger Schritten und Last aus.
public enum WeeklySummaryEngine {
    static let minimumDays = 4

    public static func compute(
        selectedKey: String, today: String,
        days: [String: DayRecord], sleep: [String: SleepAnalysis],
        strain: [String: StrainResult], recovery: [String: RecoveryResult],
        vitals: [String: VitalsDay]
    ) -> WeeklySummary {
        let last = selectedKey >= today ? DayKey.addDays(today, -1) : selectedKey
        let first = DayKey.addDays(last, -6)
        let current = DayKey.keys(from: first, to: last)
        let previous = DayKey.keys(from: DayKey.addDays(first, -7), to: DayKey.addDays(first, -1))

        func value(_ metric: WeeklyMetric, _ key: String) -> Double? {
            let raw: Double?
            switch metric {
            case .sleep: raw = sleep[key].flatMap { $0.hasData ? $0.sleptMinutes : nil }
            case .bodyBattery: raw = vitals[key]?.bodyBattery.flatMap { $0.calibrating ? nil : $0.high }
            case .recovery: raw = recovery[key].map { Double($0.score) }
            case .stress: raw = vitals[key]?.stress?.average
            case .load: raw = days[key]?.hrSamples.isEmpty == false ? strain[key]?.rawLoad : nil
            case .intensity: raw = vitals[key]?.intensity?.total
            case .steps: raw = days[key]?.steps.map(Double.init)
            case .restingHR: raw = VitalsEngine.positive(days[key]?.restingHR)
            case .hrv: raw = VitalsEngine.positive(days[key]?.hrvRmssd)
            }
            return raw.flatMap { $0.isFinite ? $0 : nil }
        }
        func mean(_ metric: WeeklyMetric, _ keys: [String]) -> Double? {
            let values = keys.compactMap { value(metric, $0) }
            return values.count >= minimumDays ? Stats.mean(values) : nil
        }

        let rows = WeeklyMetric.allCases.map {
            WeeklyRow(metric: $0, current: mean($0, current), previous: mean($0, previous))
        }
        return WeeklySummary(rows: rows, takeaway: takeaway(rows), firstKey: first, lastKey: last)
    }

    /// Das Wichtigste zuerst: Warnzeichen vor Fortschritt vor Gleichstand.
    static func takeaway(_ rows: [WeeklyRow]) -> WeeklyTakeaway {
        guard rows.contains(where: { $0.current != nil }) else { return .notEnoughData }
        guard rows.contains(where: { $0.trend != nil }) else { return .noComparison }
        func row(_ metric: WeeklyMetric) -> WeeklyRow? { rows.first { $0.metric == metric } }
        func worse(_ metric: WeeklyMetric) -> Bool { row(metric)?.improved == false }
        func better(_ metric: WeeklyMetric) -> Bool { row(metric)?.improved == true }

        let bodyWorse = [WeeklyMetric.hrv, .restingHR, .recovery].filter(worse).count
        let bodyBetter = [WeeklyMetric.hrv, .restingHR, .recovery].filter(better).count
        let load = row(.load)?.trend

        if load == .up, bodyWorse >= 1, bodyWorse > bodyBetter { return .overloaded }
        if let sleep = row(.sleep), sleep.improved == false, let delta = sleep.delta, delta <= -20 {
            return .shortSleep(minutes: -delta)
        }
        if bodyWorse >= 2 { return .strained }
        if worse(.stress) { return .moreStress }
        if bodyBetter >= 1, bodyWorse == 0 {
            if load == .down { return .freshened }
            if load == .up { return .fitter }
            return .improving
        }
        let moved = rows.filter { $0.improved != nil }
        if worse(.steps), worse(.intensity) { return .lessActive }
        if moved.isEmpty { return .steady }
        if moved.allSatisfy({ $0.improved == true }) { return .improving }
        return moved.count <= 2 ? .steady : .mixed
    }
}
