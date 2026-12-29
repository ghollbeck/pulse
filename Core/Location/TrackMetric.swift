import Foundation

/// Wonach die Karte eingefärbt wird. Die Rohwerte stehen in den Einstellungen.
public enum TrackMetric: String, CaseIterable, Sendable, Identifiable {
    // Herz
    case pulse, zone, effort
    // Vitalwerte im Tagesverlauf
    case stress, bodyBattery
    // Bewegung
    case pace, speed, time
    // Gelände
    case elevation, slope
    // Nur im Überblick über mehrere Tage
    case frequency, recovery, sleep, readiness, sleepScore

    public var id: String { rawValue }

    /// Ein Tag hat nur einen Wert, die Karte wäre einfarbig.
    public var needsSeveralDays: Bool {
        switch self {
        case .frequency, .recovery, .sleep, .readiness, .sleepScore: return true
        default: return false
        }
    }

    /// Hat auch an einem Ort ohne Bewegung einen Wert.
    public var coversStays: Bool {
        self == .pulse || self == .zone || self == .stress || self == .bodyBattery
    }

    public static func available(in period: TrackPeriod) -> [TrackMetric] {
        allCases.filter { period != .day || !$0.needsSeveralDays }
    }
}

/// Wie die Farbe entlang der Linie läuft.
public enum TrackRouteStyle: String, CaseIterable, Sendable, Identifiable {
    /// Durchgehender Verlauf.
    case smooth
    /// Feste Farbbänder mit klaren Schnitten.
    case steps

    public static let storageKey = "trackMap.routeStyle"

    public var id: String { rawValue }
}

/// Kalenderzeitraum der Karte. Wochen beginnen am Montag wie in den Trends.
public enum TrackPeriod: String, CaseIterable, Sendable, Identifiable {
    case day, week, month, year

    public var id: String { rawValue }

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }()

    private var component: Calendar.Component {
        switch self {
        case .day: return .day
        case .week: return .weekOfYear
        case .month: return .month
        case .year: return .year
        }
    }

    /// Erster und letzter Tag des Zeitraums, in dem `key` liegt.
    public func range(containing key: String) -> ClosedRange<String> {
        guard self != .day, let date = DayKey.date(from: key),
              let interval = Self.calendar.dateInterval(of: component, for: date) else { return key...key }
        let first = DayKey.string(from: interval.start)
        return first...max(first, DayKey.addDays(DayKey.string(from: interval.end), -1))
    }

    /// Derselbe Tag im Zeitraum davor oder danach (31. März − 1 Monat = 28. Februar).
    public func shifted(_ key: String, by count: Int) -> String {
        guard let date = DayKey.date(from: key),
              let shifted = Self.calendar.date(byAdding: component, value: count, to: date) else { return key }
        return DayKey.string(from: shifted)
    }

    public static func weekNumber(of key: String) -> Int? {
        DayKey.date(from: key).map { calendar.component(.weekOfYear, from: $0) }
    }
}

/// Verlauf eines Vitalwerts über den Tag, chronologisch.
public struct TrackCurve: Sendable {
    private let times: [Double]
    private let values: [Double]

    public init(_ points: [(t: Date, value: Double)]) {
        let usable = points.filter { $0.value.isFinite }.sorted { $0.t < $1.t }
        times = usable.map(\.t.timeIntervalSinceReferenceDate)
        values = usable.map(\.value)
    }

    /// Zwischen zwei Messungen linear. Beim Gehen gibt es keinen Stresswert, die
    /// Lücke überbrücken deshalb die Werte davor und danach, höchstens 90 Minuten.
    func value(at date: Date, maxGap: Double = 90 * 60, edge: Double = 15 * 60) -> Double? {
        guard let first = times.first, let last = times.last else { return nil }
        let t = date.timeIntervalSinceReferenceDate
        if t <= first { return first - t <= edge ? values[0] : nil }
        if t >= last { return t - last <= edge ? values[values.count - 1] : nil }
        var low = 0, high = times.count - 1
        while high - low > 1 {
            let middle = (low + high) / 2
            if times[middle] <= t { low = middle } else { high = middle }
        }
        guard times[high] - times[low] <= maxGap else {
            if t - times[low] <= edge { return values[low] }
            return times[high] - t <= edge ? values[high] : nil
        }
        return values[low] + (values[high] - values[low]) * (t - times[low]) / max(times[high] - times[low], 1)
    }
}

/// Was die Messgrößen über den Weg hinaus brauchen.
public struct TrackContext: Sendable {
    /// Ohne gemessenen Ruhepuls rechnet auch die StrainEngine mit 62.
    public static let fallbackRestingHR = 62.0

    public var maxHR: Double
    public var restingHR: [String: Double]
    /// Tageswerte in Prozent.
    public var recovery: [String: Double]
    public var sleep: [String: Double]
    public var readiness: [String: Double] = [:]
    public var sleepScore: [String: Double] = [:]
    public var stress: [String: TrackCurve] = [:]
    public var bodyBattery: [String: TrackCurve] = [:]
    public var grid: TrackGrid?

    public init(
        maxHR: Double = StrainConfig().maxHR, restingHR: [String: Double] = [:],
        recovery: [String: Double] = [:], sleep: [String: Double] = [:], grid: TrackGrid? = nil
    ) {
        self.maxHR = maxHR
        self.restingHR = restingHR
        self.recovery = recovery
        self.sleep = sleep
        self.grid = grid
    }

    /// Tageswerte der Größen, die nur einen Wert je Tag haben.
    public func dailyValues(_ metric: TrackMetric) -> [String: Double] {
        switch metric {
        case .recovery: return recovery
        case .sleep: return sleep
        case .readiness: return readiness
        case .sleepScore: return sleepScore
        default: return [:]
        }
    }

    /// Einmal je Tag auflösen statt je Punkt.
    public func day(_ key: String) -> Day {
        Day(
            start: DayKey.date(from: key), maxHR: maxHR, restingHR: restingHR[key] ?? Self.fallbackRestingHR,
            recovery: recovery[key], sleep: sleep[key], readiness: readiness[key], sleepScore: sleepScore[key],
            stress: stress[key], bodyBattery: bodyBattery[key], grid: grid
        )
    }

    public struct Day: Sendable {
        /// Langsamer schwankt Puls je Strecke nur noch mit den Pausen.
        private static let effortMinimumSpeed = 0.8

        let start: Date?
        let maxHR: Double
        let restingHR: Double
        let recovery: Double?
        let sleep: Double?
        let readiness: Double?
        let sleepScore: Double?
        let stress: TrackCurve?
        let bodyBattery: TrackCurve?
        let grid: TrackGrid?

        /// Messwert an einem Punkt; nil, wenn es dort keinen gibt.
        /// Einheiten: bpm, % der Pulsreserve, Schläge je 100 m, m/s (Tempo), km/h,
        /// Stunden seit Mitternacht, m, %, Tage, %, %. Vitalwerte 0–100.
        public func value(_ sample: TrackSample, onFoot: Bool, _ metric: TrackMetric) -> Double? {
            switch metric {
            case .pulse:
                return sample.bpm
            case .zone:
                guard let bpm = sample.bpm, maxHR > restingHR + 20 else { return nil }
                return Stats.clamp((bpm - restingHR) / (maxHR - restingHR) * 100, 0, 100)
            case .effort:
                // Physiological Cost Index: Schläge über Ruhepuls je Strecke.
                guard onFoot, let bpm = sample.bpm, sample.speed >= Self.effortMinimumSpeed else { return nil }
                return max(0, bpm - restingHR) / (sample.speed * 60) * 100
            case .pace:
                return onFoot ? sample.speed : nil
            case .speed:
                return sample.speed * 3.6
            case .time:
                return start.map { Stats.clamp(sample.t.timeIntervalSince($0) / 3600, 0, 24) }
            case .elevation:
                return sample.altitude
            case .slope:
                return sample.slope
            case .frequency:
                return grid?.count(sample.lat, sample.lon)
            case .recovery:
                return recovery
            case .sleep:
                return sleep
            case .stress:
                return stress?.value(at: sample.t)
            case .bodyBattery:
                return bodyBattery?.value(at: sample.t)
            case .readiness:
                return readiness
            case .sleepScore:
                return sleepScore
            }
        }
    }
}

/// Zählt, an wie vielen Tagen ein Fleck von rund 30 m betreten wurde.
public struct TrackGrid: Sendable {
    private struct Cell { var day: Int32; var count: Int32 }

    private static let size = 30.0
    private var cells: [Int64: Cell] = [:]

    public init(days: [TrackDay]) {
        for (index, day) in days.enumerated() {
            if Task.isCancelled { return }
            for run in day.runs {
                var last: TrackSample?
                for sample in run.samples {
                    if let last {
                        // Zwischen weit auseinanderliegenden Punkten auffüllen.
                        let length = TrackAnalyzer.distance(last.lat, last.lon, sample.lat, sample.lon)
                        let steps = min(40, Int(length / (Self.size / 2)))
                        for step in 1..<max(1, steps) {
                            let f = Double(step) / Double(steps)
                            visit(last.lat + (sample.lat - last.lat) * f, last.lon + (sample.lon - last.lon) * f, Int32(index))
                        }
                    }
                    visit(sample.lat, sample.lon, Int32(index))
                    last = sample
                }
            }
        }
    }

    public func count(_ lat: Double, _ lon: Double) -> Double? {
        let (row, column) = Self.position(lat, lon)
        return cells[Self.key(row.rounded(.down), column.rounded(.down))].map { Double($0.count) }
    }

    /// Zählt auch die nächstgelegenen Nachbarfelder, weil das GPS um einige Meter streut.
    private mutating func visit(_ lat: Double, _ lon: Double, _ day: Int32) {
        let (y, x) = Self.position(lat, lon)
        let row = y.rounded(.down), column = x.rounded(.down)
        let nextRow = y - row < 0.5 ? row - 1 : row + 1
        let nextColumn = x - column < 0.5 ? column - 1 : column + 1
        for r in [row, nextRow] {
            for c in [column, nextColumn] {
                let key = Self.key(r, c)
                if let cell = cells[key] {
                    if cell.day != day { cells[key] = Cell(day: day, count: cell.count + 1) }
                } else {
                    cells[key] = Cell(day: day, count: 1)
                }
            }
        }
    }

    private static func position(_ lat: Double, _ lon: Double) -> (Double, Double) {
        // Je Breitengrad derselbe Maßstab, sonst passten die Spalten nicht zusammen.
        let scale = cos(lat.rounded() * .pi / 180)
        return (lat * 111_195 / size, lon * 111_195 * scale / size)
    }

    private static func key(_ row: Double, _ column: Double) -> Int64 {
        Int64(row) << 32 | (Int64(column) & 0xFFFF_FFFF)
    }
}
