import Foundation

/// Erfundene GPS-Spuren für den Demo-Modus, entlang bekannter Orte im Berliner
/// Tiergarten. Deterministisch aus dem Datum, wird nie gespeichert.
public enum DemoTracks {
    public static func points(for record: DayRecord) -> [TrackPoint] {
        guard let dayStart = DayKey.date(from: record.date),
              let dayEnd = DayKey.date(from: DayKey.addDays(record.date, 1)),
              dayStart < dayEnd else { return [] }
        let now = Date()
        guard dayStart <= now else { return [] }

        var rng = SeededRNG(seed: seed(record.date))
        var builder = Builder(rng: rng, place: homes[Int(rng.next() % UInt64(homes.count))], time: dayStart)
        for event in plan(record, home: builder.place, dayStart: dayStart, dayEnd: dayEnd, rng: &rng) {
            builder.stay(until: event.start)
            switch event.kind {
            case .walk(let route):
                builder.move(along: route, from: event.start, to: event.end, style: .walk)
            case .workout(let style):
                builder.move(laps: style, from: event.start, to: event.end)
            case .indoor:
                builder.stay(until: event.end)
            }
        }
        builder.stay(until: dayEnd)
        return builder.points.filter { $0.t < dayEnd && $0.t <= now }
    }

    // MARK: - Orte (grobe, öffentliche Koordinaten)

    fileprivate struct Place: Equatable {
        var lat: Double
        var lon: Double
    }

    private static let gate = Place(lat: 52.5163, lon: 13.3777)     // Brandenburger Tor
    private static let column = Place(lat: 52.5145, lon: 13.3501)   // Siegessäule
    private static let bellevue = Place(lat: 52.5175, lon: 13.3533) // Schloss Bellevue
    private static let culture = Place(lat: 52.5188, lon: 13.3650)  // Haus der Kulturen der Welt
    private static let reichstag = Place(lat: 52.5186, lon: 13.3762)
    private static let park = Place(lat: 52.5126, lon: 13.3640)     // südlicher Tiergarten

    private static let homes = [bellevue, culture, column]
    private static let works = [gate, reichstag]
    /// Rundwege, die alle Start- und Zielorte berühren.
    fileprivate static let loops = [
        [gate, column, bellevue, culture, reichstag],
        [gate, park, column, bellevue, culture, reichstag],
    ]

    /// Erfundene sanfte Hügel, damit Höhe und Steigung im Demo etwas zeigen.
    /// Der echte Tiergarten ist flach.
    private static func altitude(_ place: Place) -> Double {
        52 + 14 * sin((place.lon - 13.35) * 420) + 9 * cos((place.lat - 52.51) * 900)
    }

    /// Erfundener Puls für Demo-Tage, deren Minutenpuls die App nach 28 Tagen
    /// verworfen hat: sonst wären Monat und Jahr im Demo fast grau.
    public static func pulse(for record: DayRecord, points: [TrackPoint]) -> [HRSample] {
        guard record.hrSamples.isEmpty else { return record.hrSamples }
        let resting = record.restingHR ?? 55
        var result: [HRSample] = []
        var level = resting + 12
        for point in points where point.t.timeIntervalSince(result.last?.t ?? .distantPast) >= 60 {
            let speed = point.speed ?? 0
            // Schnelle Punkte sind im Demo Radfahrten, die weniger anstrengen als Laufen.
            let target = resting + 12 + (speed > 6 ? 62 : speed * 24)
            level += (target - level) * 0.35
            let wave = 4 * sin(point.t.timeIntervalSinceReferenceDate / 210)
            result.append(HRSample(t: point.t, bpm: (level + wave).rounded()))
        }
        return result
    }

    // MARK: - Tagesplan

    private struct Event {
        enum Kind {
            case walk([Place])
            case workout(Style)
            case indoor
        }
        var kind: Kind
        var start: Date
        var end: Date
    }

    fileprivate enum Style {
        case walk, run, intervals, ride

        var speed: Double {
            switch self {
            case .walk: return 1.35
            case .run: return 2.9
            case .intervals: return 3.0
            case .ride: return 8.4
            }
        }

        /// Sekunden zwischen zwei Punkten, ergibt rund 10 m (Rad 25 m).
        var interval: Int {
            switch self {
            case .walk: return 7
            case .run, .intervals, .ride: return 3
            }
        }
    }

    /// Zwei Wege am Tag, um die Workouts herum gelegt.
    private static func plan(
        _ record: DayRecord, home: Place, dayStart: Date, dayEnd: Date, rng: inout SeededRNG
    ) -> [Event] {
        var workouts: [Event] = []
        for workout in record.workouts.sorted(by: { $0.start < $1.start }) {
            let start = max(workout.start, dayStart)
            let end = min(workout.end, dayEnd)
            guard end.timeIntervalSince(start) >= 60, start >= workouts.last?.end ?? dayStart else { continue }
            workouts.append(Event(kind: kind(of: workout.name), start: start, end: end))
        }

        let work = works[Int(rng.next() % UInt64(works.count))]
        let wake = record.mainSleep?.end ?? dayStart
        let out = route(from: home, to: work, rng: &rng)
        let back = route(from: work, to: home, rng: &rng)
        let morning = max(
            dayStart.addingTimeInterval(Double.random(in: 8.2...9.4, using: &rng) * 3600),
            wake.addingTimeInterval(40 * 60)
        )
        let evening = dayStart.addingTimeInterval(Double.random(in: 15.0...16.2, using: &rng) * 3600)

        func fit(_ route: [Place], at wished: Date) -> Event {
            let duration = length(route) / Style.walk.speed
            var start = wished
            for workout in workouts
            where start < workout.end.addingTimeInterval(1200) && start.addingTimeInterval(duration + 900) > workout.start {
                start = workout.end.addingTimeInterval(1800)
            }
            return Event(kind: .walk(route), start: start, end: start.addingTimeInterval(duration))
        }

        let first = fit(out, at: morning)
        let second = fit(back, at: max(evening, first.end.addingTimeInterval(90 * 60)))
        let walks = [first, second].filter { $0.end < dayEnd.addingTimeInterval(-20 * 60) }
        return (workouts + walks).sorted { $0.start < $1.start }
    }

    private static func kind(of name: String) -> Event.Kind {
        let name = name.lowercased()
        func matches(_ words: [String]) -> Bool { words.contains { name.contains($0) } }
        if matches(["kraft", "strength", "weight", "yoga", "pilates"]) { return .indoor }
        if matches(["rad", "bike", "ride", "cycl"]) { return .workout(.ride) }
        if matches(["intervall", "interval"]) { return .workout(.intervals) }
        if matches(["spazier", "gehen", "walk", "wander", "hike"]) { return .workout(.walk) }
        return .workout(.run)
    }

    /// Ein zufälliger Rundweg in zufälliger Richtung, davon das Stück von a nach b.
    private static func route(from a: Place, to b: Place, rng: inout SeededRNG) -> [Place] {
        let lap = lap(from: a, rng: &rng)
        let end = lap.firstIndex(of: b) ?? lap.count - 1
        return Array(lap[0...end])
    }

    /// Geschlossene Runde, die an `place` beginnt und endet.
    fileprivate static func lap(from place: Place, rng: inout SeededRNG) -> [Place] {
        var loop = loops[Int(rng.next() % UInt64(loops.count))]
        if rng.next() % 2 == 0 { loop.reverse() }
        let start = loop.firstIndex(of: place) ?? 0
        return Array(loop[start...] + loop[..<start]) + [loop[start]]
    }

    fileprivate static func length(_ route: [Place]) -> Double {
        zip(route, route.dropFirst()).reduce(0) {
            $0 + TrackAnalyzer.distance($1.0.lat, $1.0.lon, $1.1.lat, $1.1.lon)
        }
    }

    /// FNV-1a; der Hasher der Standardbibliothek liefert je Start andere Werte.
    private static func seed(_ text: String) -> UInt64 {
        text.utf8.reduce(0xCBF2_9CE4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 }
    }

    // MARK: - Punkte erzeugen

    private struct Builder {
        var rng: SeededRNG
        var place: Place
        var time: Date
        var points: [TrackPoint] = []

        /// In Ruhe meldet sich das GPS nur alle paar Minuten und ungenauer.
        mutating func stay(until end: Date) {
            var t = time.addingTimeInterval(20)
            while t < end.addingTimeInterval(-20) {
                add(place, at: t, offset: (random(-9, 9), random(-9, 9)), accuracy: random(14, 34), speed: 0)
                t = t.addingTimeInterval(random(280, 660))
            }
            time = max(time, end)
        }

        mutating func move(laps style: Style, from start: Date, to end: Date) {
            // Ganze Runden, der Rest als Hin- und Rückweg: endet, wo es losging.
            let lap = DemoTracks.lap(from: place, rng: &rng)
            let lapLength = DemoTracks.length(lap)
            let total = speeds(style, seconds: Int(end.timeIntervalSince(start))).reduce(0, +)
            let rounds = Int(total / lapLength)
            let rest = total - Double(rounds) * lapLength
            travel(style, from: start, to: end) { distance in
                let covered = distance * total
                if covered < Double(rounds) * lapLength {
                    return (lap, covered.truncatingRemainder(dividingBy: lapLength))
                }
                let onRest = covered - Double(rounds) * lapLength
                return (lap, min(onRest, rest - onRest))
            }
        }

        mutating func move(along route: [Place], from start: Date, to end: Date, style: Style) {
            let length = DemoTracks.length(route)
            travel(style, from: start, to: end) { (route, $0 * length) }
            place = route.last ?? place
        }

        /// `position` bildet den Anteil der Gesamtstrecke (0…1) auf Weg und Meter ab.
        private mutating func travel(
            _ style: Style, from start: Date, to end: Date, position: (Double) -> (route: [Place], meters: Double)
        ) {
            let seconds = Int(end.timeIntervalSince(start))
            guard seconds > 0 else { return }
            let speeds = speeds(style, seconds: seconds)
            let total = speeds.reduce(0, +)
            let phase = random(0, 6)
            var covered = 0.0
            for second in 0...seconds {
                if second % style.interval == 0 || second == seconds {
                    let (route, meters) = position(min(1, covered / total))
                    let drift = Double(second)
                    add(
                        smoothPosition(route, meters),
                        at: start.addingTimeInterval(drift),
                        offset: (
                            2.5 * sin(drift / 41 + phase) + random(-0.8, 0.8),
                            2.5 * cos(drift / 53 + phase) + random(-0.8, 0.8)
                        ),
                        accuracy: random(4, 9),
                        speed: max(0, speeds[min(second, seconds - 1)] + random(-0.12, 0.12))
                    )
                }
                if second < seconds { covered += speeds[second] }
            }
            time = end
        }

        /// Tempo je Sekunde; gleicher Stil und gleiche Dauer ergeben gleiche Werte.
        private func speeds(_ style: Style, seconds: Int) -> [Double] {
            (0..<max(0, seconds)).map { second in
                let t = Double(second)
                let wave = 0.09 * sin(t / 140) + 0.06 * sin(t / 47)
                switch style {
                case .walk: return style.speed * (1 + wave * 0.7)
                case .run, .ride: return style.speed * (1 + wave * 1.4)
                case .intervals:
                    // Einlaufen, dann 3 min schnell, 2 min locker.
                    guard second >= 480, second < seconds - 300 else { return 2.6 * (1 + wave) }
                    return ((second - 480) % 300 < 180 ? 4.1 : 2.1) * (1 + wave * 0.5)
                }
            }
        }

        /// Ecken gerundet und Geraden leicht geschwungen, wie echte Parkwege.
        private func smoothPosition(_ route: [Place], _ meters: Double) -> Place {
            let length = DemoTracks.length(route)
            let window = [-30.0, -15, 0, 15, 30].map { Stats.clamp(meters + $0, 0, length) }
            let spots = window.map { DemoTracks.Builder.position(route, $0) }
            var place = Place(lat: Stats.mean(spots.map(\.lat)), lon: Stats.mean(spots.map(\.lon)))
            let sway = 9 * sin(meters / 75) * min(1, min(meters, length - meters) / 100)
            place.lat += sway / 111_195
            return place
        }

        private static func position(_ route: [Place], _ meters: Double) -> Place {
            var rest = meters
            for (a, b) in zip(route, route.dropFirst()) {
                let leg = TrackAnalyzer.distance(a.lat, a.lon, b.lat, b.lon)
                if rest <= leg {
                    let f = leg > 0 ? rest / leg : 0
                    return Place(lat: a.lat + (b.lat - a.lat) * f, lon: a.lon + (b.lon - a.lon) * f)
                }
                rest -= leg
            }
            return route[route.count - 1]
        }

        private mutating func add(
            _ place: Place, at t: Date, offset: (north: Double, east: Double), accuracy: Double, speed: Double
        ) {
            points.append(TrackPoint(
                t: t,
                lat: place.lat + offset.north / 111_195,
                lon: place.lon + offset.east / (111_195 * cos(place.lat * .pi / 180)),
                accuracy: accuracy,
                speed: speed,
                altitude: DemoTracks.altitude(place)
            ))
        }

        private mutating func random(_ low: Double, _ high: Double) -> Double {
            Double.random(in: low...high, using: &rng)
        }
    }
}
