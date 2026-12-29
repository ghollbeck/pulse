import Foundation

/// Pulsverteilung je Tag in ganzen Schlägen. Macht das Maximum über gleitende
/// 30-Tage-Fenster billig, auch bei Jahren mit Minutenpuls.
public struct PulseHistogram: Sendable {
    private static let size = 256
    private var days: [String: [Int32]] = [:]

    public init(_ records: [String: DayRecord]) {
        for (key, record) in records where !record.hrSamples.isEmpty {
            var counts = [Int32](repeating: 0, count: Self.size)
            for sample in record.hrSamples where sample.bpm.isFinite && sample.bpm > 0 {
                counts[min(Self.size - 1, Int(sample.bpm.rounded()))] += 1
            }
            days[key] = counts
        }
    }

    /// Robuster beobachteter Maxpuls (97,5. Perzentil); nil bei zu wenig Werten,
    /// damit Artefakte nicht zählen.
    public func maximum(for window: [DayRecord], percentile: Double = 0.975) -> Double? {
        var sums = [Int32](repeating: 0, count: Self.size)
        for record in window {
            guard let counts = days[record.date] else { continue }
            for i in 0..<Self.size { sums[i] += counts[i] }
        }
        let total = sums.reduce(0) { $0 + Int($1) }
        guard total >= 300 else { return nil }
        let target = Int((Double(total - 1) * percentile).rounded(.up))
        var seen = 0
        for (bpm, count) in sums.enumerated() {
            seen += Int(count)
            if seen > target { return Double(bpm) }
        }
        return nil
    }
}
