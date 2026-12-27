import Foundation

/// Farbskala, angepasst an das, was gerade auf der Karte liegt: So sind auch an
/// einem ruhigen Tag Unterschiede zu sehen.
public struct TrackScale: Equatable, Sendable {
    public let metric: TrackMetric
    public let low: Double  // bpm oder m/s
    public let high: Double

    /// Langes Sitzen soll die Skala nicht allein bestimmen.
    private static let maxStayWeight: TimeInterval = 10 * 60
    private static let maxSampleWeight: TimeInterval = 60

    /// 5. bis 95. Perzentil, zeitgewichtet. nil ohne Werte.
    public init?(days: [TrackDay], metric: TrackMetric) {
        var values: [(value: Double, weight: Double)] = []
        for day in days {
            for run in day.runs where metric == .pulse || run.kind == .onFoot {
                let samples = run.samples
                for (index, sample) in samples.enumerated() {
                    let value: Double
                    switch metric {
                    case .pulse:
                        guard let bpm = sample.bpm else { continue }
                        value = bpm
                    case .pace:
                        // Stehen ist kein Tempo.
                        guard sample.speed >= TrackFormat.minimumSpeed else { continue }
                        value = sample.speed
                    }
                    let before = samples[max(0, index - 1)].t
                    let after = samples[min(samples.count - 1, index + 1)].t
                    let weight = Stats.clamp(after.timeIntervalSince(before) / 2, 0.1, Self.maxSampleWeight)
                    values.append((value, weight))
                }
            }
            if metric == .pulse {
                for stay in day.stays {
                    guard let bpm = stay.bpm else { continue }
                    values.append((bpm, Stats.clamp(stay.minutes * 60, 1, Self.maxStayWeight)))
                }
            }
        }
        values = values.filter { $0.value.isFinite }
        guard !values.isEmpty else { return nil }
        values.sort { $0.value < $1.value }
        let total = values.reduce(0) { $0 + $1.weight }

        func percentile(_ p: Double) -> Double {
            var sum = 0.0
            for entry in values {
                sum += entry.weight
                if sum >= total * p { return entry.value }
            }
            return values[values.count - 1].value
        }

        var low = percentile(0.05)
        var high = percentile(0.95)
        let minSpan = metric == .pulse ? 25.0 : 0.8
        if high - low < minSpan {
            low = max(0, (low + high - minSpan) / 2)
            high = low + minSpan
        }
        self.metric = metric
        self.low = low
        self.high = high
    }

    /// Lage auf der Skala, 0 (niedrig/langsam) bis 1 (hoch/schnell).
    public func position(_ value: Double) -> Double {
        guard value.isFinite, high > low else { return 0 }
        return Stats.clamp((value - low) / (high - low), 0, 1)
    }
}

public enum TrackFormat {
    /// Darunter gilt: steht.
    static let minimumSpeed = 0.5

    /// Tempo in min/km ("5:42") aus m/s; nil im Stehen.
    public static func pace(_ speed: Double) -> String? {
        guard speed.isFinite, speed >= minimumSpeed else { return nil }
        let seconds = Int((1000 / speed).rounded())
        let rest = seconds % 60
        return "\(seconds / 60):\(rest < 10 ? "0" : "")\(rest)"
    }
}
