import Foundation

/// Zeitraum, den die Karte zeigt.
enum TrackSpan: Int, CaseIterable, Identifiable, Sendable {
    case day = 1
    case week = 7
    case month = 30

    var id: Int { rawValue }

    /// Tage bis einschließlich `end`.
    func keys(endingAt end: String) -> [String] {
        DayKey.keys(from: DayKey.addDays(end, 1 - rawValue), to: end)
    }
}

/// Linienstück mit durchgehend gleicher Machart, fertig für einen Renderer.
struct TrackLine: Hashable, Sendable {
    struct Point: Hashable, Sendable {
        var lat: Double
        var lon: Double
        /// Lage auf der Farbskala, 0–1; nil = kein Wert.
        var level: Double?
    }

    var points: [Point]
    /// Anteil der Strecke bis zu jedem Punkt, 0–1.
    var locations: [Double]
    /// Fahrten treten gegenüber Fußwegen zurück.
    var isTransport: Bool
    var isColored: Bool
}

/// Ort mit Aufenthalten; mehrere am selben Fleck sind zusammengefasst.
struct TrackPlace: Hashable, Sendable {
    var lat: Double
    var lon: Double
    var minutes: Double
    /// Lage auf der Puls-Skala, 0–1.
    var pulseLevel: Double?
}

/// Ein Zeitpunkt auf dem Weg: gescrubbt, angetippt oder angeflogen.
struct TrackPick: Equatable, Sendable {
    enum Activity: Sendable { case onFoot, transport, stay }

    var time: Date
    /// nil in Aufzeichnungslücken.
    var sample: TrackSample?
    var activity: Activity?

    /// Tempo gilt nur zu Fuß.
    var speed: Double? { activity == .onFoot ? sample?.speed : nil }

    func value(for metric: TrackMetric) -> Double? {
        metric == .pulse ? sample?.bpm : speed
    }
}

/// Balken des Zeitstreifens.
struct TrackStrip: Sendable {
    enum Bar: Equatable, Sendable {
        case gap
        case noValue
        case value(Double) // Lage auf der Farbskala, 0–1
    }

    static let count = 72

    var window: DateInterval
    var bars: [Bar]

    func time(at fraction: Double) -> Date {
        window.start.addingTimeInterval(window.duration * min(max(fraction, 0), 1))
    }

    func fraction(of time: Date) -> Double {
        min(max(time.timeIntervalSince(window.start) / window.duration, 0), 1)
    }
}

/// Alles, was Karte und Panel zeigen, einmal abseits des Main-Threads berechnet.
/// Enthält beide Metriken, damit der Wechsel sofort geht.
struct TrackScene: Sendable, Identifiable {
    struct Bounds: Sendable {
        var minLat: Double, maxLat: Double, minLon: Double, maxLon: Double
    }

    let id = UUID()
    /// Gleicher Schlüssel = gleicher Ausschnitt, die Kamera bleibt stehen.
    let frameKey: String
    let days: [TrackDay]
    let isSingleDay: Bool
    let scales: [TrackMetric: TrackScale]
    let lines: [TrackMetric: [TrackLine]]
    let places: [TrackPlace]
    let bounds: Bounds?
    /// Minutenpuls während der Aufzeichnung.
    let heartRate: [HRSample]
    let averagePulse: Double?
    let highest: TrackPick?
    let lowest: TrackPick?
    let distance: Double
    /// Mittleres Tempo zu Fuß in m/s.
    let averageSpeed: Double?
    /// Nur bei einem einzelnen Tag.
    let strips: [TrackMetric: TrackStrip]

    var isEmpty: Bool { bounds == nil }

    init(frameKey: String, days: [TrackDay], isSingleDay: Bool, heartRate allHeartRate: [HRSample]) {
        self.frameKey = frameKey
        self.days = days
        self.isSingleDay = isSingleDay

        var scales: [TrackMetric: TrackScale] = [:]
        for metric in TrackMetric.allCases {
            scales[metric] = TrackScale(days: days, metric: metric)
        }
        self.scales = scales

        // Über viele Tage reicht ein gröberer Weg, sonst werden es zu viele Overlays.
        let spacing: Double = days.count > 7 ? 25 : days.count > 1 ? 10 : 3
        var lines: [TrackMetric: [TrackLine]] = [:]
        for metric in TrackMetric.allCases {
            lines[metric] = days.flatMap(\.runs).flatMap {
                Self.lines(of: $0, metric: metric, scale: scales[metric], spacing: spacing)
            }
        }
        self.lines = lines
        places = Self.places(days.flatMap(\.stays), scale: scales[.pulse])
        bounds = Self.bounds(of: days)

        let spans = Self.spans(of: days)
        let heartRate = Self.located(allHeartRate, in: spans)
        self.heartRate = heartRate
        averagePulse = Self.averagePulse(heartRate, days: days)
        highest = Self.extreme(heartRate, days: days, by: >)
        lowest = Self.extreme(heartRate, days: days, by: <)

        let distance = days.reduce(0) { $0 + $1.distance }
        let moving = days.reduce(0) { $0 + $1.movingTime }
        self.distance = distance
        averageSpeed = distance >= 100 && moving >= 60 ? distance / moving : nil

        strips = isSingleDay && !days.isEmpty
            ? Self.strips(day: days[0], spans: spans, heartRate: heartRate, scales: scales)
            : [:]
    }

    // MARK: - Auswahl

    func pick(at time: Date) -> TrackPick {
        Self.pick(at: time, days: days, heartRate: heartRate)
    }

    /// Nächster Punkt auf dem Weg innerhalb von `radius` Metern.
    func pick(nearLat lat: Double, lon: Double, within radius: Double) -> TrackPick? {
        var best = radius
        var result: TrackPick?
        for day in days {
            for run in day.runs {
                for sample in run.samples {
                    let d = TrackAnalyzer.distance(lat, lon, sample.lat, sample.lon)
                    if d < best {
                        best = d
                        result = TrackPick(
                            time: sample.t,
                            sample: sample,
                            activity: run.kind == .onFoot ? .onFoot : .transport
                        )
                    }
                }
            }
            for stay in day.stays {
                let d = TrackAnalyzer.distance(lat, lon, stay.lat, stay.lon)
                if d < best {
                    best = d
                    result = TrackPick(
                        time: stay.start,
                        sample: TrackSample(t: stay.start, lat: stay.lat, lon: stay.lon, speed: 0, bpm: stay.bpm),
                        activity: .stay
                    )
                }
            }
        }
        return result
    }

    private static func pick(at time: Date, days: [TrackDay], heartRate: [HRSample]) -> TrackPick {
        guard var sample = TrackAnalyzer.nearest(in: days, to: time) else {
            return TrackPick(time: time, sample: nil, activity: nil)
        }
        // Aufenthalte kennen nur ihren Mittelwert, der Minutenpuls ist genauer.
        if let bpm = bpm(at: time, in: heartRate) { sample.bpm = bpm }
        return TrackPick(time: time, sample: sample, activity: activity(at: time, days: days))
    }

    private static func bpm(at time: Date, in samples: [HRSample]) -> Double? {
        var low = 0
        var high = samples.count
        while low < high {
            let mid = (low + high) / 2
            if samples[mid].t <= time { low = mid + 1 } else { high = mid }
        }
        guard low > 0, time.timeIntervalSince(samples[low - 1].t) < 120 else { return nil }
        return samples[low - 1].bpm
    }

    private static func activity(at time: Date, days: [TrackDay]) -> TrackPick.Activity? {
        var best = TimeInterval.infinity
        var result: TrackPick.Activity?
        func consider(_ start: Date, _ end: Date, _ activity: TrackPick.Activity) {
            let gap = max(start.timeIntervalSince(time), time.timeIntervalSince(end), 0)
            if gap < best {
                best = gap
                result = activity
            }
        }
        for day in days {
            for run in day.runs {
                guard let first = run.samples.first, let last = run.samples.last else { continue }
                consider(first.t, last.t, run.kind == .onFoot ? .onFoot : .transport)
            }
            for stay in day.stays { consider(stay.start, stay.end, .stay) }
        }
        return result
    }

    // MARK: - Linien

    /// Kurze Stücke halten den Verlauf genau und das Zeichnen schnell.
    private static let chunk = 90

    private static func lines(of run: TrackRun, metric: TrackMetric, scale: TrackScale?, spacing: Double) -> [TrackLine] {
        let isTransport = run.kind == .transport
        var points: [TrackLine.Point] = []
        var kept: TrackSample?
        for (index, sample) in run.samples.enumerated() {
            if let kept {
                let gap = TrackAnalyzer.distance(kept.lat, kept.lon, sample.lat, sample.lon)
                let isLast = index == run.samples.count - 1
                guard gap >= spacing || (isLast && gap > 0.1) else { continue }
            }
            kept = sample
            let value = metric == .pulse ? sample.bpm : (isTransport ? nil : sample.speed)
            points.append(.init(lat: sample.lat, lon: sample.lon, level: zipLevel(value, scale)))
        }
        guard points.count >= 2 else { return [] }

        var result: [TrackLine] = []
        var start = 0
        func colored(_ i: Int) -> Bool { points[i].level != nil && points[i + 1].level != nil }
        for i in 0..<(points.count - 1) {
            let isLast = i == points.count - 2
            guard isLast || colored(i + 1) != colored(i) || i + 1 - start >= chunk else { continue }
            result.append(line(Array(points[start...(i + 1)]), isTransport: isTransport, isColored: colored(i)))
            start = i + 1
        }
        return result
    }

    private static func zipLevel(_ value: Double?, _ scale: TrackScale?) -> Double? {
        guard let value, let scale else { return nil }
        return scale.position(value)
    }

    private static func line(_ points: [TrackLine.Point], isTransport: Bool, isColored: Bool) -> TrackLine {
        var sums = [0.0]
        for i in 1..<points.count {
            let step = TrackAnalyzer.distance(points[i - 1].lat, points[i - 1].lon, points[i].lat, points[i].lon)
            sums.append(sums[i - 1] + step)
        }
        let total = max(sums[sums.count - 1], 0.001)
        return TrackLine(
            points: points,
            locations: sums.map { $0 / total },
            isTransport: isTransport,
            isColored: isColored
        )
    }

    // MARK: - Orte und Ausschnitt

    private static func places(_ stays: [TrackStay], scale: TrackScale?) -> [TrackPlace] {
        struct Group {
            var lat: Double, lon: Double, minutes = 0.0, weighted = 0.0, pulseMinutes = 0.0
        }
        var groups: [Group] = []
        for stay in stays {
            let index = groups.firstIndex { TrackAnalyzer.distance($0.lat, $0.lon, stay.lat, stay.lon) < 60 }
            var group = index.map { groups[$0] } ?? Group(lat: stay.lat, lon: stay.lon)
            group.minutes += stay.minutes
            if let bpm = stay.bpm {
                group.weighted += bpm * max(stay.minutes, 1)
                group.pulseMinutes += max(stay.minutes, 1)
            }
            if let index { groups[index] = group } else { groups.append(group) }
        }
        return groups.map { group in
            TrackPlace(
                lat: group.lat,
                lon: group.lon,
                minutes: group.minutes,
                pulseLevel: zipLevel(group.pulseMinutes > 0 ? group.weighted / group.pulseMinutes : nil, scale)
            )
        }
    }

    private static func bounds(of days: [TrackDay]) -> Bounds? {
        var result: Bounds?
        func add(_ lat: Double, _ lon: Double) {
            guard var b = result else {
                result = Bounds(minLat: lat, maxLat: lat, minLon: lon, maxLon: lon)
                return
            }
            b.minLat = min(b.minLat, lat)
            b.maxLat = max(b.maxLat, lat)
            b.minLon = min(b.minLon, lon)
            b.maxLon = max(b.maxLon, lon)
            result = b
        }
        for day in days {
            for run in day.runs { run.samples.forEach { add($0.lat, $0.lon) } }
            for stay in day.stays { add(stay.lat, stay.lon) }
        }
        return result
    }

    // MARK: - Puls

    private struct Span {
        var start: Date
        var end: Date
    }

    /// Aufgezeichnete Zeiten, sortiert und verschmolzen.
    private static func spans(of days: [TrackDay]) -> [Span] {
        let raw = days.flatMap { day in
            day.runs.compactMap { run -> Span? in
                guard let first = run.samples.first, let last = run.samples.last else { return nil }
                return Span(start: first.t, end: last.t)
            } + day.stays.map { Span(start: $0.start, end: $0.end) }
        }
        var result: [Span] = []
        for span in raw.sorted(by: { $0.start < $1.start }) {
            if let last = result.last, span.start <= last.end.addingTimeInterval(60) {
                result[result.count - 1].end = max(last.end, span.end)
            } else {
                result.append(span)
            }
        }
        return result
    }

    /// Nur gültige Werte, zu denen es auch einen Ort gibt.
    private static func located(_ samples: [HRSample], in spans: [Span]) -> [HRSample] {
        var index = 0
        let valid = samples.filter { $0.bpm > 0 && $0.bpm.isFinite }
        return valid.sorted { $0.t < $1.t }.filter { sample in
            let end = sample.t.addingTimeInterval(60)
            while index < spans.count, spans[index].end < sample.t { index += 1 }
            return index < spans.count && spans[index].start < end
        }
    }

    private static func averagePulse(_ samples: [HRSample], days: [TrackDay]) -> Double? {
        let values = samples.isEmpty
            ? days.flatMap(\.runs).flatMap(\.samples).compactMap(\.bpm)
            : samples.map(\.bpm)
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    private static func extreme(
        _ samples: [HRSample],
        days: [TrackDay],
        by areInOrder: (Double, Double) -> Bool
    ) -> TrackPick? {
        for sample in samples.sorted(by: { areInOrder($0.bpm, $1.bpm) }).prefix(5) {
            var hit = pick(at: sample.t.addingTimeInterval(30), days: days, heartRate: samples)
            guard hit.sample != nil else { continue }
            hit.sample?.bpm = sample.bpm
            return hit
        }
        return nil
    }

    // MARK: - Zeitstreifen

    private static func strips(
        day: TrackDay,
        spans: [Span],
        heartRate: [HRSample],
        scales: [TrackMetric: TrackScale]
    ) -> [TrackMetric: TrackStrip] {
        guard let start = spans.first?.start, let end = spans.last?.end else { return [:] }
        // Mindestens eine Stunde, damit ein frischer Tag nicht aufgebläht wirkt.
        let window = DateInterval(start: start, duration: max(end.timeIntervalSince(start), 3600))
        let count = TrackStrip.count
        let width = window.duration / Double(count)

        var covered = [Bool](repeating: false, count: count)
        for i in 0..<count {
            let from = start.addingTimeInterval(Double(i) * width)
            let to = from.addingTimeInterval(width)
            covered[i] = spans.contains { $0.start < to && $0.end >= from }
        }
        func bars(_ values: [(t: Date, value: Double)], _ scale: TrackScale?) -> [TrackStrip.Bar] {
            var sums = [Double](repeating: 0, count: count)
            var counts = [Int](repeating: 0, count: count)
            for (t, value) in values {
                let i = min(max(Int(t.timeIntervalSince(start) / width), 0), count - 1)
                sums[i] += value
                counts[i] += 1
            }
            return (0..<count).map { i in
                if counts[i] > 0, let scale { return .value(scale.position(sums[i] / Double(counts[i]))) }
                return covered[i] ? .noValue : .gap
            }
        }

        let walked = day.runs.filter { $0.kind == .onFoot }.flatMap(\.samples)
        // Balken schmaler als eine Minute: Lücken zwischen den Minutenwerten füllen.
        var pulse = heartRate.map { (t: $0.t, value: $0.bpm) }
        if width < 60 {
            pulse = []
            for i in 0..<count {
                let t = start.addingTimeInterval((Double(i) + 0.5) * width)
                if let value = bpm(at: t, in: heartRate) { pulse.append((t: t, value: value)) }
            }
        }
        return [
            .pulse: TrackStrip(window: window, bars: bars(pulse, scales[.pulse])),
            .pace: TrackStrip(window: window, bars: bars(walked.map { (t: $0.t, value: $0.speed) }, scales[.pace])),
        ]
    }
}
