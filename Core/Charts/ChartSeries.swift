import Foundation

/// Ein Punkt einer Detailstufe. Zeiten als Sekunden seit Referenzdatum, damit
/// beim Zoomen (bis 120 Bilder/s) keine Date-Umrechnung anfällt.
public struct ChartPoint: Equatable, Sendable {
    /// Beginn und Ende des Zeitraums, für den der Wert steht.
    public let x0: Double
    public let x1: Double
    public let lo: Double
    public let mean: Double
    public let hi: Double
    /// Punkte verschiedener Abschnitte werden nicht verbunden.
    public let segment: Int

    public var x: Double { (x0 + x1) / 2 }

    public init(x0: Double, x1: Double, lo: Double, mean: Double, hi: Double, segment: Int = 0) {
        self.x0 = x0
        self.x1 = x1
        self.lo = lo
        self.mean = mean
        self.hi = hi
        self.segment = segment
    }
}

/// Eine Detailstufe einer Reihe, sichtbar bis zur Fensterbreite `maxSpan`.
public struct ChartLOD: Equatable, Sendable {
    public enum Unit: Int, Sendable { case sample, minutes, hours, day, week, month }

    public let unit: Unit
    public let maxSpan: Double
    public let points: [ChartPoint]

    public init(unit: Unit, maxSpan: Double, points: [ChartPoint]) {
        self.unit = unit
        self.maxSpan = maxSpan
        self.points = points
    }

    /// Indizes, die das Fenster berühren, plus je ein Nachbar, damit Linien
    /// über den Rand hinauslaufen.
    public func visible(from start: Double, to end: Double) -> Range<Int> {
        guard !points.isEmpty, end >= start else { return 0..<0 }
        let lower = Self.firstIndex(points) { $0.x1 >= start }
        let upper = Self.firstIndex(points) { $0.x0 > end }
        return max(0, lower - 1)..<min(points.count, max(lower, upper) + 1)
    }

    /// Nächster Punkt; nil, wenn er weiter als `tolerance` weg liegt.
    public func nearest(to x: Double, tolerance: Double) -> ChartPoint? {
        let index = Self.firstIndex(points) { $0.x >= x }
        var best: ChartPoint?
        for candidate in [index - 1, index] where points.indices.contains(candidate) {
            let point = points[candidate]
            if best == nil || abs(point.x - x) < abs(best!.x - x) { best = point }
        }
        guard let best else { return nil }
        if x >= best.x0 && x <= best.x1 { return best }
        return min(abs(best.x0 - x), abs(best.x1 - x)) <= tolerance ? best : nil
    }

    private static func firstIndex(_ points: [ChartPoint], where predicate: (ChartPoint) -> Bool) -> Int {
        var low = 0
        var high = points.count
        while low < high {
            let mid = (low + high) / 2
            if predicate(points[mid]) { high = mid } else { low = mid + 1 }
        }
        return low
    }
}

public enum ChartMath {
    public static let hour = 3600.0
    public static let day = 86_400.0

    public static func smoothstep(_ x: Double, _ from: Double, _ to: Double) -> Double {
        guard from != to else { return x >= to ? 1 : 0 }
        let t = Stats.clamp((x - from) / (to - from), 0, 1)
        return t * t * (3 - 2 * t)
    }

    /// Deckkraft je Detailstufe bei einer Fensterbreite. Um jede Grenze herum
    /// wird logarithmisch überblendet; die Summe bleibt 1. Ist die gröbste
    /// Stufe begrenzt, verschwindet die Reihe jenseits davon.
    public static func weights(_ limits: [Double], span: Double) -> [Double] {
        let half = log(1.22)
        let x = log(max(span, 1))
        /// 0 unterhalb, 1 oberhalb der Grenze
        func above(_ limit: Double) -> Double {
            guard limit.isFinite else { return 0 }
            return smoothstep(x, log(limit) - half, log(limit) + half)
        }
        return limits.indices.map { index in
            let entered = index == 0 ? 1 : above(limits[index - 1])
            return max(0, entered - above(limits[index]))
        }
    }

    /// Runde Achsenschritte (1 und 5 × 10ⁿ) in absteigender Größe. Jeder teilt den
    /// nächstgrößeren, damit beim Überblenden keine krummen Zwischenwerte stehen.
    public static func niceSteps(for range: Double) -> [Double] {
        guard range.isFinite, range > 0 else { return [] }
        let exponent = floor(log10(range))
        return stride(from: exponent + 1, through: exponent - 2, by: -1).flatMap { e in
            [5.0, 1.0].map { $0 * pow(10, e) }
        }
    }
}

// MARK: - Detailstufen bauen

public enum ChartBuilder {
    /// Messwerte unverändert; Lücken über `maxGap` trennen Abschnitte.
    public static func raw(_ samples: [(t: Double, value: Double)], maxGap: Double) -> [ChartPoint] {
        var segment = 0
        var previous: Double?
        var result: [ChartPoint] = []
        result.reserveCapacity(samples.count)
        for sample in samples where sample.value.isFinite {
            if let previous, sample.t - previous > maxGap { segment += 1 }
            previous = sample.t
            result.append(ChartPoint(x0: sample.t, x1: sample.t, lo: sample.value, mean: sample.value, hi: sample.value, segment: segment))
        }
        return result
    }

    /// Fasst chronologische Messwerte zu festen Zeitfenstern mit Min/Ø/Max zusammen.
    public static func buckets(_ samples: [(t: Double, value: Double)], size: Double, maxGap: Double) -> [ChartPoint] {
        var result: [ChartPoint] = []
        var segment = 0
        var current = -Double.infinity
        var lo = 0.0, hi = 0.0, sum = 0.0
        var count = 0
        var previousEnd: Double?

        func flush() {
            guard count > 0 else { return }
            if let previousEnd, current - previousEnd > maxGap { segment += 1 }
            previousEnd = current + size
            result.append(ChartPoint(x0: current, x1: current + size, lo: lo, mean: sum / Double(count), hi: hi, segment: segment))
        }

        for sample in samples where sample.value.isFinite {
            let bucket = floor(sample.t / size) * size
            if bucket != current {
                flush()
                current = bucket
                lo = sample.value
                hi = sample.value
                sum = 0
                count = 0
            }
            lo = min(lo, sample.value)
            hi = max(hi, sample.value)
            sum += sample.value
            count += 1
        }
        flush()
        return result
    }

    /// Tageswerte. `maxGapDays` fehlende Tage unterbrechen die Linie.
    public static func days(_ pairs: [(key: String, value: Double)], maxGapDays: Int = 7) -> [ChartPoint] {
        grouped(pairs, maxGap: Double(maxGapDays) * ChartMath.day) { Calendar.current.dateInterval(of: .day, for: $0) }
    }

    /// Kalenderwochen ab Montag.
    public static func weeks(_ pairs: [(key: String, value: Double)]) -> [ChartPoint] {
        var calendar = Calendar.current
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return grouped(pairs, maxGap: 28 * ChartMath.day) { calendar.dateInterval(of: .weekOfYear, for: $0) }
    }

    public static func months(_ pairs: [(key: String, value: Double)]) -> [ChartPoint] {
        grouped(pairs, maxGap: 92 * ChartMath.day) { Calendar.current.dateInterval(of: .month, for: $0) }
    }

    /// Tag, Woche und Monat als fertige Stufen.
    public static func calendarLODs(_ pairs: [(key: String, value: Double)]) -> [ChartLOD] {
        [
            ChartLOD(unit: .day, maxSpan: 75 * ChartMath.day, points: days(pairs)),
            ChartLOD(unit: .week, maxSpan: 300 * ChartMath.day, points: weeks(pairs)),
            ChartLOD(unit: .month, maxSpan: .infinity, points: months(pairs)),
        ]
    }

    private static func grouped(
        _ pairs: [(key: String, value: Double)],
        maxGap: Double,
        interval: (Date) -> DateInterval?
    ) -> [ChartPoint] {
        var result: [ChartPoint] = []
        var segment = 0
        var open: DateInterval?
        var values: [Double] = []

        func flush() {
            guard let open, let lo = values.min(), let hi = values.max() else { return }
            let start = open.start.timeIntervalSinceReferenceDate
            if let last = result.last, start - last.x1 > maxGap { segment += 1 }
            result.append(ChartPoint(
                x0: start,
                x1: open.end.timeIntervalSinceReferenceDate,
                lo: lo, mean: Stats.mean(values), hi: hi, segment: segment
            ))
        }

        for pair in pairs.sorted(by: { $0.key < $1.key }) where pair.value.isFinite {
            guard let midnight = DayKey.date(from: pair.key),
                  let period = interval(midnight.addingTimeInterval(12 * 3600)) else { continue }
            if period != open {
                flush()
                open = period
                values = []
            }
            values.append(pair.value)
        }
        flush()
        return result
    }
}

// MARK: - Geglättete Kurve

public enum Smoothing {
    /// Lokale lineare Regression mit Tricube-Gewichten (LOESS) über die Zeit.
    /// Liefert Werte im Abstand `step`; Lücken über `maxGap` bleiben offen.
    public static func loess(
        _ samples: [(t: Double, value: Double)],
        bandwidth: Double = 50 * 60,
        step: Double = 5 * 60,
        maxGap: Double = 45 * 60
    ) -> [ChartPoint] {
        let usable = samples.filter { $0.value.isFinite && $0.t.isFinite }.sorted { $0.t < $1.t }
        guard usable.count >= 5, bandwidth > 0, step > 0 else { return [] }

        var result: [ChartPoint] = []
        var segment = 0
        var start = 0
        while start < usable.count {
            var end = start
            while end + 1 < usable.count, usable[end + 1].t - usable[end].t <= maxGap { end += 1 }
            if end - start >= 4 {
                let part = usable[start...end]
                let last = part[end].t
                var x = part[start].t
                while true {
                    if let value = fit(part, at: x, bandwidth: bandwidth) {
                        result.append(ChartPoint(x0: x, x1: x, lo: value, mean: value, hi: value, segment: segment))
                    }
                    if x >= last { break }
                    x = min(x + step, last)
                }
                segment += 1
            }
            start = end + 1
        }
        return result
    }

    private static func fit(_ samples: ArraySlice<(t: Double, value: Double)>, at x: Double, bandwidth: Double) -> Double? {
        var sw = 0.0, sx = 0.0, sy = 0.0, sxx = 0.0, sxy = 0.0
        var lowest = Double.infinity, highest = -Double.infinity
        for sample in samples {
            let distance = abs(sample.t - x) / bandwidth
            guard distance < 1 else { continue }
            let cube = 1 - distance * distance * distance
            let w = cube * cube * cube
            let dx = (sample.t - x) / bandwidth
            sw += w
            sx += w * dx
            sy += w * sample.value
            sxx += w * dx * dx
            sxy += w * dx * sample.value
            lowest = min(lowest, sample.value)
            highest = max(highest, sample.value)
        }
        guard sw > 0 else { return nil }
        let determinant = sw * sxx - sx * sx
        let value = determinant > 1e-9 ? (sxx * sy - sx * sxy) / determinant : sy / sw
        // Am Rand darf die Gerade nicht über die Messwerte hinausschießen.
        return Stats.clamp(value, lowest, highest)
    }
}
