import Foundation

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
    /// Mittelwerte nach Verweildauer, für Puls und Zone.
    var values: [TrackMetric: Double]
}

/// Ein Zeitpunkt auf dem Weg: gescrubbt, angetippt oder angeflogen.
struct TrackPick: Equatable, Sendable {
    enum Activity: Sendable { case onFoot, transport, stay }

    var time: Date
    /// nil in Aufzeichnungslücken.
    var sample: TrackSample?
    var activity: Activity?
}

/// Balken des Zeitstreifens.
struct TrackStrip: Sendable {
    enum Bar: Equatable, Sendable {
        case gap
        case noValue
        case value(Double)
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

/// Balken im Überblick: ein Tag, im Jahr ein Monat.
struct TrackPeriodBar: Identifiable, Sendable {
    /// Erster Tag; ein Tipp öffnet diesen Tag bzw. Monat.
    var key: String
    var distance = 0.0
    var hasTrack = false
    /// Mittelwert je Messgröße, färbt den Balken wie die Karte.
    var values: [TrackMetric: Double] = [:]

    var id: String { key }
}

/// Die große Zahl, wenn nichts ausgewählt ist.
struct TrackHeadline: Equatable {
    enum Kind { case average, typicalTime, steepest, mostOften }
    var value: Double?
    var kind: Kind
}

/// Alles, was Karte und Panel zeigen, einmal abseits des Main-Threads berechnet.
/// Enthält alle Skalen, damit der Wechsel der Messgröße sofort geht; die Linien
/// entstehen je Messgröße, Darstellung und Zoomstufe bei Bedarf (`artwork`).
struct TrackScene: Sendable, Identifiable {
    struct Bounds: Sendable {
        var minLat: Double, maxLat: Double, minLon: Double, maxLon: Double
    }

    let id = UUID()
    /// Gleicher Schlüssel = gleicher Ausschnitt, die Kamera bleibt stehen.
    let frameKey: String
    let period: TrackPeriod
    let days: [TrackDay]
    let context: TrackContext
    let scales: [TrackMetric: TrackScale]
    let places: [TrackPlace]
    let bounds: Bounds?
    /// Minutenpuls während der Aufzeichnung, nur bei einem einzelnen Tag.
    let heartRate: [HRSample]
    let averagePulse: Double?
    let highest: TrackPick?
    let lowest: TrackPick?
    let distance: Double
    let movingTime: TimeInterval
    /// Mittleres Tempo zu Fuß in m/s.
    let averageSpeed: Double?
    /// Tage, an denen es unterwegs etwas zu zeichnen gibt, nicht nur Aufenthalte.
    let daysWithPaths: Int
    /// Davon mit Höhe. Ältere Aufzeichnungen haben keine.
    let daysWithAltitude: Int
    /// Nur bei einem einzelnen Tag.
    let strips: [TrackMetric: TrackStrip]
    /// Nur im Überblick.
    let bars: [TrackPeriodBar]
    private let artworks = TrackArtworkCache()

    var isSingleDay: Bool { period == .day }
    var isEmpty: Bool { bounds == nil }

    /// nil, wenn die Task inzwischen abgebrochen wurde.
    static func build(
        frameKey: String, period: TrackPeriod, range: ClosedRange<String>, load: TrackLoad
    ) async -> TrackScene? {
        // Rechnet lange: die abgebrochene Task soll es nicht erst am Ende merken.
        guard !Task.isCancelled else { return nil }
        let scene = TrackScene(frameKey: frameKey, period: period, range: range, load: load)
        return Task.isCancelled ? nil : scene
    }

    private init(frameKey: String, period: TrackPeriod, range: ClosedRange<String>, load: TrackLoad) {
        let days = load.days.map(\.day)
        let isSingleDay = period == .day
        var context = load.context
        if !isSingleDay { context.grid = TrackGrid(days: days) }
        self.frameKey = frameKey
        self.period = period
        self.days = days
        self.context = context

        let metrics = TrackMetric.available(in: period)
        var scales: [TrackMetric: TrackScale] = [:]
        for metric in metrics where !Task.isCancelled {
            scales[metric] = TrackScale(days: days, metric: metric, context: context)
        }
        self.scales = scales
        places = Self.places(days, context: context, limit: isSingleDay || period == .week ? nil : 40)
        bounds = Self.bounds(of: days)

        let heartRate = isSingleDay ? load.days.flatMap(\.heartRate) : []
        self.heartRate = heartRate
        let pulseCount = load.days.reduce(0) { $0 + $1.pulseCount }
        averagePulse = pulseCount > 0
            ? load.days.reduce(0) { $0 + $1.pulseSum } / Double(pulseCount)
            : scales[.pulse]?.mean
        highest = Self.extreme(heartRate, days: days, by: >)
        lowest = Self.extreme(heartRate, days: days, by: <)

        let distance = days.reduce(0) { $0 + $1.distance }
        let moving = days.reduce(0) { $0 + $1.movingTime }
        self.distance = distance
        movingTime = moving
        averageSpeed = distance >= 100 && moving >= 60 ? distance / moving : nil
        daysWithPaths = days.filter { !$0.runs.isEmpty }.count
        daysWithAltitude = days.filter { day in
            day.runs.contains { $0.samples.contains { $0.altitude != nil } }
        }.count

        strips = isSingleDay && !days.isEmpty
            ? Self.strips(day: days[0], metrics: metrics, context: context, heartRate: heartRate)
            : [:]
        bars = isSingleDay || days.isEmpty
            ? []
            : Self.bars(days, period: period, range: range, metrics: metrics, context: context)
    }

    // MARK: - Werte

    /// Messwert an der gewählten Stelle. Tempo, Aufwand und Höhe gibt es nur unterwegs.
    func value(of pick: TrackPick, _ metric: TrackMetric) -> Double? {
        guard let sample = pick.sample, let activity = pick.activity else { return nil }
        if activity == .stay, [.speed, .elevation, .slope].contains(metric) { return nil }
        return context.day(DayKey.string(from: sample.t)).value(sample, onFoot: activity == .onFoot, metric)
    }

    func headline(_ metric: TrackMetric) -> TrackHeadline {
        let scale = scales[metric]
        switch metric {
        case .pulse: return TrackHeadline(value: averagePulse, kind: .average)
        case .pace: return TrackHeadline(value: averageSpeed, kind: .average)
        case .time: return TrackHeadline(value: scale?.median, kind: .typicalTime)
        case .slope: return TrackHeadline(value: scale?.top, kind: .steepest)
        case .frequency: return TrackHeadline(value: scale?.maximum, kind: .mostOften)
        case .recovery, .sleep, .readiness, .sleepScore:
            // Jeder Tag zählt gleich, egal wie lang der Weg war.
            let values = days.compactMap { context.dailyValues(metric)[$0.dayKey] }
            return TrackHeadline(value: values.isEmpty ? nil : Stats.mean(values), kind: .average)
        case .zone, .effort, .speed, .elevation, .stress, .bodyBattery:
            return TrackHeadline(value: scale?.mean, kind: .average)
        }
    }

    // MARK: - Zeichnung

    /// Blockiert, nur abseits des Main Threads aufrufen. nil nach Abbruch.
    func artwork(_ key: TrackArtwork.Key) -> TrackArtwork? {
        if let cached = artworks.value(for: key) { return cached }
        var artwork = TrackArtwork()
        if let level = key.zoomLevel {
            artwork.groups = TrackGeometry.build(
                days: days, metric: key.metric, scale: scales[key.metric], context: context,
                style: key.style, metersPerPoint: pow(2, Double(level))
            ).groups
        } else {
            for day in days {
                let context = self.context.day(day.dayKey)
                artwork.lines += day.runs.flatMap {
                    Self.lines(of: $0, metric: key.metric, scale: scales[key.metric], context: context)
                }
            }
        }
        guard !Task.isCancelled else { return nil }
        artworks.store(artwork, for: key)
        return artwork
    }

    /// Der einzelne Tag behält den stufenlosen Verlauf von MapKit.
    func usesGradient(_ metric: TrackMetric, _ style: TrackRouteStyle) -> Bool {
        isSingleDay && style == .smooth && metric != .zone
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

    fileprivate static func pick(at time: Date, days: [TrackDay], heartRate: [HRSample]) -> TrackPick {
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

    private static func lines(
        of run: TrackRun, metric: TrackMetric, scale: TrackScale?, context: TrackContext.Day
    ) -> [TrackLine] {
        let spacing = 3.0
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
            let value = context.value(sample, onFoot: !isTransport, metric)
            let level = value.flatMap { value in scale?.position(value) }
            points.append(.init(lat: sample.lat, lon: sample.lon, level: level))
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

    /// `limit`: nur die Orte mit der meisten Zeit, sonst verdecken sie die Wege.
    private static func places(_ days: [TrackDay], context: TrackContext, limit: Int?) -> [TrackPlace] {
        struct Group {
            var lat: Double, lon: Double, minutes = 0.0
            var sums: [TrackMetric: (value: Double, weight: Double)] = [:]
        }
        var groups: [Group] = []
        for day in days {
            let context = context.day(day.dayKey)
            for stay in day.stays {
                let index = groups.firstIndex {
                    // Erst grob vergleichen: über ein Jahr sind es Tausende Aufenthalte.
                    abs($0.lat - stay.lat) < 0.0006 && TrackAnalyzer.distance($0.lat, $0.lon, stay.lat, stay.lon) < 60
                }
                var group = index.map { groups[$0] } ?? Group(lat: stay.lat, lon: stay.lon)
                group.minutes += stay.minutes
                for metric in TrackMetric.allCases where metric.coversStays {
                    guard let value = context.value(stay.sample, onFoot: false, metric) else { continue }
                    let weight = max(stay.minutes, 1)
                    let old = group.sums[metric] ?? (0, 0)
                    group.sums[metric] = (old.value + value * weight, old.weight + weight)
                }
                if let index { groups[index] = group } else { groups.append(group) }
            }
        }
        if let limit, groups.count > limit {
            groups = Array(groups.sorted { $0.minutes > $1.minutes }.prefix(limit))
        }
        return groups.map { group in
            TrackPlace(
                lat: group.lat, lon: group.lon, minutes: group.minutes,
                values: group.sums.mapValues { $0.value / $0.weight }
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
    static func located(_ samples: [HRSample], in days: [TrackDay]) -> [HRSample] {
        let spans = spans(of: days)
        var index = 0
        let valid = samples.filter { $0.bpm > 0 && $0.bpm.isFinite }
        return valid.sorted { $0.t < $1.t }.filter { sample in
            let end = sample.t.addingTimeInterval(60)
            while index < spans.count, spans[index].end < sample.t { index += 1 }
            return index < spans.count && spans[index].start < end
        }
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
        metrics: [TrackMetric],
        context: TrackContext,
        heartRate: [HRSample]
    ) -> [TrackMetric: TrackStrip] {
        let spans = spans(of: [day])
        let context = context.day(day.dayKey)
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
        func bars(_ values: [(t: Date, value: Double)]) -> [TrackStrip.Bar] {
            var sums = [Double](repeating: 0, count: count)
            var counts = [Int](repeating: 0, count: count)
            for (t, value) in values {
                let i = min(max(Int(t.timeIntervalSince(start) / width), 0), count - 1)
                sums[i] += value
                counts[i] += 1
            }
            return (0..<count).map { i in
                if counts[i] > 0 { return .value(sums[i] / Double(counts[i])) }
                return covered[i] ? .noValue : .gap
            }
        }

        // Balken schmaler als eine Minute: Lücken zwischen den Minutenwerten füllen.
        var pulse = heartRate.map { (t: $0.t, value: $0.bpm) }
        if width < 60 {
            pulse = []
            for i in 0..<count {
                let t = start.addingTimeInterval((Double(i) + 0.5) * width)
                if let value = bpm(at: t, in: heartRate) { pulse.append((t: t, value: value)) }
            }
        }
        return Dictionary(uniqueKeysWithValues: metrics.map { metric in
            var values: [(t: Date, value: Double)] = []
            if metric.coversStays {
                values = pulse.compactMap { beat in
                    context.value(TrackSample(t: beat.t, lat: 0, lon: 0, speed: 0, bpm: beat.value), onFoot: false, metric)
                        .map { (t: beat.t, value: $0) }
                }
            } else {
                for run in day.runs {
                    for sample in run.samples {
                        guard let value = context.value(sample, onFoot: run.kind == .onFoot, metric) else { continue }
                        values.append((t: sample.t, value: value))
                    }
                }
            }
            return (metric, TrackStrip(window: window, bars: bars(values)))
        })
    }

    // MARK: - Balken im Überblick

    private static func bars(
        _ days: [TrackDay], period: TrackPeriod, range: ClosedRange<String>,
        metrics: [TrackMetric], context: TrackContext
    ) -> [TrackPeriodBar] {
        // Im Jahr ein Balken je Monat: der Schlüssel ist dessen erster Tag.
        func barKey(_ key: String) -> String { period == .year ? key.prefix(7) + "-01" : key }
        var bars: [TrackPeriodBar] = []
        var indices: [String: Int] = [:]
        for key in DayKey.keys(from: range.lowerBound, to: range.upperBound) where barKey(key) == key {
            indices[key] = bars.count
            bars.append(TrackPeriodBar(key: key))
        }
        var sums = [[TrackMetric: (value: Double, weight: Double)]](repeating: [:], count: bars.count)
        for day in days {
            guard let index = indices[barKey(day.dayKey)], !Task.isCancelled else { continue }
            bars[index].distance += day.distance
            bars[index].hasTrack = true
            let context = context.day(day.dayKey)
            for metric in metrics {
                var total = 0.0, weight = 0.0
                for run in day.runs {
                    for sample in run.samples {
                        guard let value = context.value(sample, onFoot: run.kind == .onFoot, metric) else { continue }
                        total += value
                        weight += 1
                    }
                }
                let old = sums[index][metric] ?? (0, 0)
                sums[index][metric] = (old.value + total, old.weight + weight)
            }
        }
        for index in bars.indices {
            bars[index].values = sums[index].compactMapValues { $0.weight > 0 ? $0.value / $0.weight : nil }
        }
        return bars
    }
}

// MARK: - Zeichnung

/// Linien einer Messgröße: entweder mit echtem Verlauf (ein Tag) oder als
/// Gruppen gleicher Farbe für eine Zoomstufe.
struct TrackArtwork: Sendable {
    struct Key: Hashable, Sendable {
        var metric: TrackMetric
        var style: TrackRouteStyle
        /// Zweierlogarithmus der Meter je Bildschirmpunkt; nil = unabhängig vom Zoom.
        var zoomLevel: Int?
    }

    var lines: [TrackLine] = []
    var groups: [TrackGeometry.Group] = []
}

private final class TrackArtworkCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(key: TrackArtwork.Key, artwork: TrackArtwork)] = []
    private let limit = 10

    func value(for key: TrackArtwork.Key) -> TrackArtwork? {
        lock.withLock { entries.first { $0.key == key }?.artwork }
    }

    func store(_ artwork: TrackArtwork, for key: TrackArtwork.Key) {
        lock.withLock {
            entries.removeAll { $0.key == key }
            if entries.count >= limit { entries.removeFirst() }
            entries.append((key, artwork))
        }
    }
}
