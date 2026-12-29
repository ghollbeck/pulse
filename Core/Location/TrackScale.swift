import Foundation

/// Farbskala, angepasst an das, was gerade auf der Karte liegt: So sind auch an
/// einem ruhigen Tag Unterschiede zu sehen. Für „Stufen“ kennt sie zusätzlich
/// runde Bandgrenzen; Linie, Legende und Zeitstreifen lesen alle von hier.
public struct TrackScale: Equatable, Sendable {
    public let metric: TrackMetric
    public let low: Double // Einheit siehe TrackContext.Day.value
    public let high: Double
    /// Bandgrenzen, aufsteigend. Ein Wert auf der Grenze gehört zum oberen Band.
    public let edges: [Double]
    /// Nach Zeit gewichtet.
    public let mean: Double
    public let median: Double
    /// 98. Perzentil, robust gegen einzelne Ausreißer.
    public let top: Double
    public let maximum: Double
    /// Band, in dem die meiste Zeit verging.
    public let mainBand: Int

    /// Langes Sitzen soll die Skala nicht allein bestimmen.
    private static let maxStayWeight: TimeInterval = 10 * 60
    private static let maxSampleWeight: TimeInterval = 60
    /// So viele Punkte genügen für Perzentile, auch über ein ganzes Jahr.
    private static let sampleLimit = 20_000

    /// 5. bis 95. Perzentil, zeitgewichtet. nil ohne Werte.
    public init?(days: [TrackDay], metric: TrackMetric, context: TrackContext = TrackContext()) {
        let total = days.reduce(0) { $0 + $1.runs.reduce(0) { $0 + $1.samples.count } }
        let stride = max(1, total / Self.sampleLimit)
        var position = 0
        var values: [(value: Double, weight: Double)] = []
        for day in days {
            let context = context.day(day.dayKey)
            for run in day.runs {
                let samples = run.samples
                let onFoot = run.kind == .onFoot
                for (index, sample) in samples.enumerated() {
                    position += 1
                    guard position % stride == 0,
                          let value = context.value(sample, onFoot: onFoot, metric), value.isFinite else { continue }
                    // Stehen ist kein Tempo.
                    if metric == .pace || metric == .speed, sample.speed < TrackFormat.minimumSpeed { continue }
                    let before = samples[max(0, index - 1)].t
                    let after = samples[min(samples.count - 1, index + 1)].t
                    let weight = Stats.clamp(after.timeIntervalSince(before) / 2, 0.1, Self.maxSampleWeight)
                    values.append((value, weight))
                }
            }
            if metric.coversStays {
                for stay in day.stays {
                    guard let value = context.value(stay.sample, onFoot: false, metric), value.isFinite else { continue }
                    values.append((value, Stats.clamp(stay.minutes * 60, 1, Self.maxStayWeight)))
                }
            }
        }
        guard !values.isEmpty else { return nil }
        values.sort { $0.value < $1.value }
        let sum = values.reduce(0) { $0 + $1.weight }

        func percentile(_ p: Double) -> Double {
            var running = 0.0
            for entry in values {
                running += entry.weight
                if running >= sum * p { return entry.value }
            }
            return values[values.count - 1].value
        }

        let range = Self.range(metric, percentile(0.05), percentile(0.95), max: values[values.count - 1].value)
        let edges = Self.edges(metric, range.low, range.high)
        self.metric = metric
        low = range.low
        high = range.high
        self.edges = edges
        mean = values.reduce(0) { $0 + $1.value * $1.weight } / sum
        median = percentile(0.5)
        top = percentile(0.98)
        maximum = values[values.count - 1].value
        var weights = [Double](repeating: 0, count: edges.count + 1)
        for entry in values { weights[Self.band(entry.value, edges)] += entry.weight }
        mainBand = weights.indices.max { weights[$0] < weights[$1] } ?? 0
    }

    /// Lage auf der Skala, 0 (niedrig/langsam) bis 1 (hoch/schnell).
    public func position(_ value: Double) -> Double {
        guard value.isFinite, high > low else { return 0 }
        if metric == .frequency {
            // Der Heimweg kommt hundertmal vor, ein Ausflug einmal.
            return Stats.clamp(log(max(value, low) / low) / log(high / low), 0, 1)
        }
        return Stats.clamp((value - low) / (high - low), 0, 1)
    }

    // MARK: - Bänder

    public var bandCount: Int { edges.count + 1 }

    public func band(_ value: Double) -> Int { Self.band(value, edges) }

    /// Grenzen eines Bands; nil = nach unten bzw. oben offen.
    public func bounds(ofBand index: Int) -> (lower: Double?, upper: Double?) {
        (index > 0 ? edges[index - 1] : nil, index < edges.count ? edges[index] : nil)
    }

    /// Bänder liegen gleichmäßig auf der Farbskala, damit benachbarte gut zu
    /// unterscheiden sind.
    public func level(ofBand index: Int) -> Double {
        edges.isEmpty ? 0.5 : Double(index) / Double(edges.count)
    }

    /// Zonen sind Stufen, ein Verlauf dazwischen hätte keine Bedeutung.
    public func isStepped(_ style: TrackRouteStyle) -> Bool {
        style == .steps || metric == .zone
    }

    /// Lage der Farbe auf der Farbskala, je nach Darstellung.
    public func level(_ value: Double, _ style: TrackRouteStyle) -> Double {
        isStepped(style) ? level(ofBand: band(value)) : position(value)
    }

    /// Klassen, in die eine Linie zerlegt wird: die Bänder, oder für den
    /// Verlauf so viele feine Stufen, dass das Auge keine mehr sieht.
    func classes(_ style: TrackRouteStyle) -> (edges: [Double], levels: [Double]) {
        if isStepped(style) { return (edges, (0..<bandCount).map(level(ofBand:))) }
        let count = 28
        return (
            (1..<count).map { step in
                let f = Double(step) / Double(count)
                return metric == .frequency ? low * pow(high / low, f) : low + (high - low) * f
            },
            (0..<count).map { (Double($0) + 0.5) / Double(count) }
        )
    }

    static func band(_ value: Double, _ edges: [Double]) -> Int {
        var low = 0, high = edges.count
        while low < high {
            let middle = (low + high) / 2
            if edges[middle] <= value { low = middle + 1 } else { high = middle }
        }
        return low
    }

    // MARK: - Spanne und runde Grenzen

    private static func range(_ metric: TrackMetric, _ low: Double, _ high: Double, max top: Double) -> (low: Double, high: Double) {
        let minSpan: Double
        switch metric {
        case .zone, .recovery, .stress, .bodyBattery, .readiness, .sleepScore: return (0, 100)
        case .sleep: return (50, 100)
        case .frequency: return (1, max(2, top))
        case .slope:
            let reach = Stats.clamp(max(abs(low), abs(high)), 6, 20)
            return (-reach, reach)
        case .pulse: minSpan = 25
        case .effort: minSpan = 30
        case .pace: minSpan = 0.8
        case .speed: minSpan = 3
        case .time: minSpan = 2
        case .elevation:
            // Als einzige Größe darf die Höhe unter null liegen.
            guard high - low < 20 else { return (low, high) }
            return ((low + high) / 2 - 10, (low + high) / 2 + 10)
        }
        guard high - low < minSpan else { return (low, high) }
        let start = max(0, (low + high - minSpan) / 2)
        return (start, start + minSpan)
    }

    private static func edges(_ metric: TrackMetric, _ low: Double, _ high: Double) -> [Double] {
        switch metric {
        case .zone: return StrainEngine.zoneLowerBounds.map { $0 * 100 }
        case .recovery: return [33.5, 66.5] // wie die Ampel der Erholung
        case .sleep: return [60, 70, 80, 90]
        // Dieselben Stufen wie auf den Vitalseiten, zwischen ganzen Zahlen.
        case .stress, .bodyBattery: return [25.5, 50.5, 75.5]
        case .readiness: return [24.5, 49.5, 74.5, 94.5]
        case .sleepScore: return [59.5, 79.5, 89.5]
        case .slope: return [-8, -3, 3, 8]
        case .frequency:
            // Zwischen ganzen Tagen, damit „3“ eindeutig in einem Band liegt.
            let steps: [Double] = high <= 50 ? [2, 3, 5, 10, 20] : [2, 5, 10, 20, 50]
            return steps.filter { $0 <= high }.map { $0 - 0.5 }
        case .pace: return paceEdges(low, high)
        case .pulse, .effort: return niceEdges(low, high, [5, 10, 20, 25, 50, 100, 200])
        case .speed: return niceEdges(low, high, [0.5, 1, 2, 5, 10, 20, 50, 100, 200])
        case .elevation: return niceEdges(low, high, [5, 10, 20, 25, 50, 100, 200, 250, 500, 1000, 2000])
        case .time: return niceEdges(low, high, [0.5, 1, 2, 3, 4, 6])
        }
    }

    /// Vielfache der kleinsten Schrittweite, die höchstens sechs Bänder ergibt.
    private static func niceEdges(_ low: Double, _ high: Double, _ steps: [Double]) -> [Double] {
        for step in steps {
            let first = Int((low / step).rounded(.down)) + 1
            let last = Int((high / step).rounded(.up)) - 1
            if last - first < 5 { return first <= last ? (first...last).map { Double($0) * step } : [] }
        }
        return (1...4).map { low + (high - low) * Double($0) / 5 }
    }

    /// Gleichmäßig in m/s verteilt, dann auf runde min/km gerückt.
    private static func paceEdges(_ low: Double, _ high: Double) -> [Double] {
        var result: [Double] = []
        for part in 1...5 {
            let seconds = 1000 / max(0.3, low + (high - low) * Double(part) / 6)
            let grid: Double = seconds < 480 ? 15 : seconds < 720 ? 30 : 60
            let speed = 1000 / ((seconds / grid).rounded() * grid)
            if speed > result.last ?? low, speed < high { result.append(speed) }
        }
        return result
    }
}

public enum TrackFormat {
    /// Darunter gilt: steht.
    public static let minimumSpeed = 0.5

    /// Tempo in min/km ("5:42") aus m/s; nil im Stehen.
    public static func pace(_ speed: Double) -> String? {
        guard speed.isFinite, speed >= minimumSpeed else { return nil }
        let seconds = Int((1000 / speed).rounded())
        let rest = seconds % 60
        return "\(seconds / 60):\(rest < 10 ? "0" : "")\(rest)"
    }
}
