import Foundation

/// Sportarten, nach denen sich das Training filtern lässt.
public enum Sport: String, CaseIterable, Hashable, Identifiable, Sendable {
    case gym, running, cycling, basketball, soccer, tennis, swimming, rowing, hiking, climbing, boxing, hiit, yoga
    case cardio, walking, other

    public var id: String { rawValue }

    /// Spaziergänge erkennt die Uhr von selbst. Sie haben ein eigenes Badge,
    /// zählen aber nicht als Training.
    public var isTraining: Bool { self != .walking }

    /// Das Häkchen im Journal, das diese Sportart abdeckt.
    var journalFactor: JournalFactor? {
        switch self {
        case .gym: return .gym
        case .basketball: return .basketball
        case .running, .cycling, .swimming, .rowing, .hiking, .hiit, .cardio: return .cardio
        default: return nil
        }
    }

    // Wortanfänge; das erste passende Paar gewinnt, deshalb stehen Sonderfälle oben.
    private static let words: [(Sport, [String])] = [
        (.walking, ["walk", "spazier", "gehen", "stroller"]),
        (.yoga, ["yoga", "pilates", "stretch", "dehn", "mobility", "beweglich"]),
        (.basketball, ["basketball", "streetball"]),
        (.soccer, ["soccer", "futsal", "fussball"]),
        (.tennis, ["tennis", "padel", "squash", "badminton", "pickleball", "racket", "racquet"]),
        (.swimming, ["swim", "schwimm"]),
        (.climbing, ["climb", "boulder", "kletter"]),
        (.boxing, ["box", "kickbox", "martial", "judo", "karate", "muay"]),
        (.hiit, ["hiit", "interval", "tabata", "bootcamp", "crossfit", "circuit"]),
        (.hiking, ["hik", "wander", "backpack", "rucking"]),
        (.rowing, ["rowing", "ruder"]),
        (.gym, ["gym", "strength", "weight", "kraft", "powerlift", "calisthenics", "core", "functional", "body", "resistance", "olympic", "hantel"]),
        (.cycling, ["bik", "cycl", "rad", "fahrrad", "spinning", "ergometer", "soulcycle"]),
        (.running, ["run", "lauf", "jog", "treadmill", "marathon"]),
        (.cardio, ["cardio", "ausdauer", "aerobic", "elliptical", "crosstrainer", "stair", "jump", "seil", "danc", "tanz", "zumba", "ski"]),
    ]

    /// Aus Googles Sportart oder einem Namen auf Deutsch oder Englisch.
    public init(named text: String) {
        let parts = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "ß", with: "ss")
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        self = Self.words.first { _, starts in parts.contains { part in starts.contains { part.hasPrefix($0) } } }?.0 ?? .other
    }

    public init(_ workout: Workout) {
        let typed = workout.type.map(Sport.init(named:)) ?? .other
        self = typed == .other ? Sport(named: workout.name) : typed
    }

    public init(_ exercise: LoggedExercise) {
        switch exercise.muscle {
        case .mobility: self = .yoga
        case .cardio:
            let known = Sport(named: exercise.key.replacingOccurrences(of: "custom_", with: ""))
            let sport = known == .other ? Sport(named: exercise.name) : known
            self = sport == .other ? .cardio : sport
        default: self = .gym
        }
    }

    public func label(_ language: PulseLanguage) -> String {
        let de = language == .de
        switch self {
        case .gym: return "Gym"
        case .running: return de ? "Laufen" : "Running"
        case .cycling: return de ? "Radfahren" : "Cycling"
        case .basketball: return "Basketball"
        case .soccer: return de ? "Fußball" : "Soccer"
        case .tennis: return de ? "Tennis & Co." : "Racket sports"
        case .swimming: return de ? "Schwimmen" : "Swimming"
        case .rowing: return de ? "Rudern" : "Rowing"
        case .hiking: return de ? "Wandern" : "Hiking"
        case .climbing: return de ? "Klettern" : "Climbing"
        case .boxing: return de ? "Kampfsport" : "Boxing"
        case .hiit: return "HIIT"
        case .yoga: return de ? "Yoga & Dehnen" : "Yoga & mobility"
        case .cardio: return de ? "Ausdauer" : "Cardio"
        case .walking: return de ? "Gehen" : "Walking"
        case .other: return de ? "Sonstiges" : "Other"
        }
    }

    public var symbol: String {
        switch self {
        case .gym: return "dumbbell.fill"
        case .running, .cardio: return "figure.run"
        case .cycling: return "figure.outdoor.cycle"
        case .basketball: return "basketball.fill"
        case .soccer: return "soccerball"
        case .tennis: return "tennis.racket"
        case .swimming: return "figure.pool.swim"
        case .rowing: return "figure.rower"
        case .hiking: return "figure.hiking"
        case .climbing: return "figure.climbing"
        case .boxing: return "figure.boxing"
        case .hiit: return "figure.highintensity.intervaltraining"
        case .yoga: return "figure.yoga"
        case .walking: return "figure.walk"
        case .other: return "figure.mixed.cardio"
        }
    }
}

/// Einmal Sport: was die Uhr gemessen, der Nutzer eingetragen oder im Journal
/// abgehakt hat, zu einer Einheit zusammengeführt.
public struct FitnessSession: Hashable, Identifiable, Sendable {
    public let id: String
    public let day: String
    public var sports: [Sport]
    /// Fehlt, wenn niemand eine Uhrzeit kennt.
    public var start: Date?
    public var end: Date?
    public var minutes: [Sport: Double] = [:]
    public var meters: [Sport: Double] = [:]
    public var averageHR: Double?
    public var strain: Double?
    public var calories: Double?
    public var logged: LoggedWorkout?
    public var isRecorded = false

    public var isTraining: Bool { logged != nil || sports.contains(where: \.isTraining) }
    public var totalMinutes: Double? { minutes.isEmpty ? nil : minutes.values.reduce(0, +) }
    /// Uhrzeit des Beginns in Stunden, 18:30 = 18.5.
    public var startHour: Double? { start.map(Self.hour) }

    public static func hour(_ date: Date) -> Double {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return Double(parts.hour ?? 0) + Double(parts.minute ?? 0) / 60
    }
}

public enum FitnessSessions {
    /// Alle Einheiten ab `from`, älteste zuerst.
    public static func build(
        days: [String: DayRecord], log: [LoggedWorkout], journal: [String: JournalEntry], from: String? = nil, today: String
    ) -> [FitnessSession] {
        let logged = Dictionary(grouping: log, by: \.day)
        var keys = Set(logged.keys)
        keys.formUnion(days.filter { !$0.value.workouts.isEmpty }.keys)
        keys.formUnion(journal.filter { !$0.value.factors.isDisjoint(with: JournalFactor.training + [.exercised]) }.keys)
        return keys.filter { $0 <= today && $0 >= (from ?? "") }.sorted().flatMap {
            day($0, record: days[$0], logged: logged[$0] ?? [], entry: journal[$0])
        }
    }

    private static func day(_ key: String, record: DayRecord?, logged: [LoggedWorkout], entry: JournalEntry?) -> [FitnessSession] {
        var free = distinct(record?.workouts ?? [])
        var result: [FitnessSession] = []

        /// Nimmt die passende Aufzeichnung heraus: mit Uhrzeit die nächste, sonst die längste.
        func take(at time: Date?, _ matches: (Sport) -> Bool) -> Workout? {
            let fitting = free.filter { workout in
                guard matches(Sport(workout)) else { return false }
                guard let time else { return true }
                return time > workout.start.addingTimeInterval(-75 * 60) && time < workout.end.addingTimeInterval(30 * 60)
            }
            let best = time.map { time in fitting.min { abs($0.start.timeIntervalSince(time)) < abs($1.start.timeIntervalSince(time)) } }
                ?? fitting.max { $0.durationMinutes < $1.durationMinutes }
            if let best { free.removeAll { $0.id == best.id } }
            return best
        }

        for workout in logged {
            let time = workout.time.flatMap { clock($0, on: key) }
            var sports: [Sport] = []
            for sport in workout.exercises.map({ Sport($0) }) where !sports.contains(sport) { sports.append(sport) }
            var recorded: [(Sport, Workout)] = []
            for sport in sports {
                if let match = take(at: time, { $0 == sport || sport == .cardio && $0.journalFactor == .cardio }) { recorded.append((sport, match)) }
            }
            if recorded.isEmpty, let sport = sports.first, let match = take(at: time, { $0 == .other }) { recorded.append((sport, match)) }
            var session = session(id: workout.id.uuidString, key, recorded, record)
            session.sports = sports
            session.logged = workout
            for exercise in workout.exercises where exercise.muscle == .cardio || exercise.muscle == .mobility {
                let sport = Sport(exercise)
                let seconds = exercise.sets.compactMap(\.seconds).reduce(0, +), meters = exercise.sets.compactMap(\.meters).reduce(0, +)
                // Was die Uhr gemessen hat, zählt nicht noch einmal.
                if seconds > 0, !recorded.contains(where: { $0.0 == sport }) {
                    session.minutes[sport, default: 0] += seconds / 60
                    // Der Lauf nach dem Gym steckt schon in der Aufzeichnung des Gyms.
                    if let whole = recorded.first?.0 { session.minutes[whole] = max(0, (session.minutes[whole] ?? 0) - seconds / 60) }
                }
                if meters > 0 { session.meters[sport] = (recorded.contains { $0.0 == sport } ? 0 : session.meters[sport] ?? 0) + meters }
            }
            if session.start == nil, let time {
                session.start = time
                session.end = session.totalMinutes.map { time.addingTimeInterval($0 * 60) }
            }
            result.append(session)
        }

        // Häkchen im Journal legen nur dann etwas an, wenn sonst nichts dazu da ist.
        for factor in JournalFactor.training where entry?.factors.contains(factor) == true {
            let known = result.flatMap(\.sports) + free.map { Sport($0) }
            guard !known.contains(where: { $0.journalFactor == factor }) else { continue }
            let sport: Sport = factor == .gym ? .gym : factor == .basketball ? .basketball : .cardio
            let match = take(at: nil) { $0 == .other }
            result.append(session(id: match?.id ?? "journal-\(key)-\(factor.rawValue)", key, match.map { [(sport, $0)] } ?? [], record, fallback: sport))
        }
        result += free.map { session(id: $0.id, key, [(Sport($0), $0)], record) }
        if entry?.factors.contains(.exercised) == true, !result.contains(where: \.isTraining) {
            result.append(session(id: "journal-\(key)", key, [], record, fallback: .other))
        }
        return result.sorted { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
    }

    private static func session(id: String, _ key: String, _ recorded: [(Sport, Workout)], _ record: DayRecord?, fallback: Sport? = nil) -> FitnessSession {
        var result = FitnessSession(id: id, day: key, sports: recorded.isEmpty ? [fallback].compactMap { $0 } : recorded.map(\.0))
        guard !recorded.isEmpty else { return result }
        result.isRecorded = true
        result.start = recorded.map(\.1.start).min()
        result.end = recorded.map(\.1.end).max()
        var beats = 0.0, time = 0.0
        for (sport, workout) in recorded {
            result.minutes[sport, default: 0] += workout.durationMinutes
            if let meters = workout.distanceMeters { result.meters[sport, default: 0] += meters }
            let samples = (record?.hrSamples ?? []).filter { $0.t >= workout.start && $0.t <= workout.end }
            if let bpm = workout.averageHR ?? (samples.count >= 3 ? Stats.mean(samples.map(\.bpm)) : nil), bpm.isFinite {
                beats += bpm * workout.durationMinutes
                time += workout.durationMinutes
            }
        }
        result.averageHR = time > 0 ? beats / time : nil
        result.strain = recorded.compactMap(\.1.strain).max()
        let calories = recorded.compactMap(\.1.calories)
        result.calories = calories.isEmpty ? nil : calories.reduce(0, +)
        return result
    }

    /// Haben Uhr und Handy dasselbe aufgezeichnet, bleibt der genauere Eintrag.
    private static func distinct(_ workouts: [Workout]) -> [Workout] {
        var result: [Workout] = []
        for workout in workouts.filter({ $0.end > $0.start }).sorted(by: { $0.start < $1.start }) {
            let sport = Sport(workout)
            let twin = result.firstIndex { other in
                let shared = min(other.end, workout.end).timeIntervalSince(max(other.start, workout.start))
                let known = Sport(other)
                return shared > 0.5 * min(other.durationMinutes, workout.durationMinutes) * 60 && (known == sport || known == .other || sport == .other)
            }
            guard let twin else { result.append(workout); continue }
            let known = Sport(result[twin])
            if known == .other && sport != .other || (known == .other) == (sport == .other) && workout.durationMinutes > result[twin].durationMinutes {
                result[twin] = workout
            }
        }
        return result
    }

    public static func clock(_ text: String, on day: String) -> Date? {
        let parts = text.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, let midnight = DayKey.date(from: day) else { return nil }
        return Calendar.current.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: midnight)
    }
}

// MARK: - Kurven

public enum FitnessMeasure: String, CaseIterable, Hashable, Identifiable, Sendable {
    /// Summen je Woche.
    case sessions, weeklyMinutes
    /// Ein Wert je Einheit.
    case duration, distance, pace, heartRate, strain
    /// Ein Wert je Trainingstag einer Übung.
    case oneRepMax, weight, reps, volume

    public var id: String { rawValue }
    /// Bei der Pace ist weniger besser.
    public var lowerIsBetter: Bool { self == .pace }
    public var isWeekly: Bool { self == .sessions || self == .weeklyMinutes }
}

public struct FitnessCurve: Hashable, Identifiable, Sendable {
    public struct Point: Hashable, Sendable {
        public let day: String
        public let value: Double
    }

    public let measure: FitnessMeasure
    public let points: [Point]
    /// Nur bei Wochensummen: dieselben Werte je Tag, für den Blick auf eine Woche.
    public let daily: [Point]
    public var id: String { measure.rawValue }

    init(measure: FitnessMeasure, points: [Point], daily: [Point] = []) {
        self.measure = measure
        self.points = points
        self.daily = daily
    }

    public func since(_ day: String) -> FitnessCurve {
        FitnessCurve(measure: measure, points: points.filter { $0.day >= day }, daily: daily.filter { $0.day >= day })
    }

    /// Mittel des letzten Drittels gegen das erste, in Prozent. Erst ab sechs
    /// Werten, darunter wäre es Zufall. Die laufende Woche zählt nicht mit.
    public var change: Double? {
        let values = (measure.isWeekly ? points.dropLast() : points[...]).map(\.value)
        guard values.count >= 6 else { return nil }
        let third = values.count / 3
        let before = Stats.mean(Array(values.prefix(third)))
        guard before > 0 else { return nil }
        return (Stats.mean(Array(values.suffix(third))) / before - 1) * 100
    }
}

public enum FitnessCurves {
    /// Kurven über alle Sportarten (`sport == nil`) oder für eine.
    public static func curves(_ sessions: [FitnessSession], sport: Sport?, today: String) -> [FitnessCurve] {
        let list = sessions.filter { session in sport.map { session.sports.contains($0) } ?? session.isTraining }
        guard let first = list.first else { return [] }
        func minutes(_ session: FitnessSession) -> Double? { sport.map { session.minutes[$0] } ?? session.totalMinutes }

        var weeks: [String] = []
        var week = TrainingAnalyzer.monday(of: first.day)
        while week <= today { weeks.append(week); week = DayKey.addDays(week, 7) }
        let byWeek = Dictionary(grouping: list) { TrainingAnalyzer.monday(of: $0.day) }
        let byDay = Dictionary(grouping: list, by: \.day).sorted { $0.key < $1.key }
        var result = [FitnessCurve(
            measure: .sessions,
            points: weeks.map { .init(day: $0, value: Double(byWeek[$0]?.count ?? 0)) },
            daily: byDay.map { .init(day: $0.key, value: Double($0.value.count)) }
        )]
        if list.contains(where: { minutes($0) != nil }) {
            result.append(FitnessCurve(measure: .weeklyMinutes, points: weeks.map { week in
                .init(day: week, value: (byWeek[week] ?? []).compactMap(minutes).reduce(0, +))
            }, daily: byDay.map { .init(day: $0.key, value: $0.value.compactMap(minutes).reduce(0, +)) }))
        }
        guard let sport else { return result }

        func add(_ measure: FitnessMeasure, _ value: (FitnessSession) -> Double?) {
            let points = list.compactMap { session in value(session).map { FitnessCurve.Point(day: session.day, value: $0) } }
            if !points.isEmpty { result.append(FitnessCurve(measure: measure, points: points)) }
        }
        add(.distance) { $0.meters[sport] }
        add(.pace) { session in
            guard [.running, .walking, .hiking].contains(sport), let meters = session.meters[sport], meters >= 500, let minutes = session.minutes[sport], minutes > 0 else { return nil }
            return minutes * 60 / (meters / 1000)
        }
        add(.duration) { $0.minutes[sport] }
        // Puls und Belastung gelten für die ganze Einheit, also nur, wenn sie aus einer Sportart besteht.
        add(.heartRate) { $0.sports.count == 1 ? $0.averageHR : nil }
        add(.strain) { $0.sports.count == 1 ? $0.strain : nil }
        return result
    }

    /// Kurven einer Übung; die aussagekräftigste zuerst.
    public static func curves(exercise key: String, in workouts: [LoggedWorkout]) -> [FitnessCurve] {
        let byDay = Dictionary(grouping: workouts.flatMap { workout in workout.exercises.filter { $0.key == key }.map { (workout.day, $0) } }, by: \.0)
        let order: [(FitnessMeasure, ([LoggedExercise]) -> Double?)] = [
            (.oneRepMax, { $0.compactMap(\.bestOneRepMax).max() }),
            (.weight, { $0.flatMap(\.sets).compactMap(\.weightKg).max() }),
            (.reps, { $0.flatMap(\.sets).compactMap(\.reps).max().map(Double.init) }),
            (.volume, { list in let sum = list.reduce(0) { $0 + $1.volume }; return sum > 0 ? sum : nil }),
            (.distance, { $0.flatMap(\.sets).compactMap(\.meters).max() }),
            (.duration, { $0.flatMap(\.sets).compactMap(\.seconds).max().map { $0 / 60 } }),
        ]
        return order.compactMap { measure, value in
            let points = byDay.keys.sorted().compactMap { day in value(byDay[day]!.map(\.1)).map { FitnessCurve.Point(day: day, value: $0) } }
            return points.isEmpty ? nil : FitnessCurve(measure: measure, points: points)
        }
    }
}

/// Wann jemand meistens trainiert.
public struct TrainingRhythm: Hashable, Sendable {
    /// Häufigste Wochentage, 1 = Sonntag wie in `Calendar`.
    public let weekdays: [Int]
    /// Mittlere Uhrzeit des Beginns in Stunden.
    public let hour: Double?

    /// Erst ab vier Einheiten.
    public init?(_ sessions: [FitnessSession]) {
        guard sessions.count >= 4 else { return nil }
        let days = sessions.compactMap { DayKey.date(from: $0.day) }.map { Calendar(identifier: .gregorian).component(.weekday, from: $0) }
        let counts = Dictionary(grouping: days, by: { $0 }).mapValues(\.count)
        // Nur Tage, die deutlich öfter vorkommen als bei gleichmäßiger Verteilung.
        weekdays = counts.filter { Double($0.value) >= 1.5 * Double(days.count) / 7 && $0.value >= 2 }
            .sorted { ($0.value, -(($0.key + 5) % 7)) > ($1.value, -(($1.key + 5) % 7)) }.prefix(3).map(\.key).sorted { ($0 + 5) % 7 < ($1 + 5) % 7 }
        let hours = sessions.compactMap(\.startHour)
        hour = hours.count >= 4 ? Stats.percentile(hours, 0.5) : nil
        if weekdays.isEmpty && hour == nil { return nil }
    }
}
