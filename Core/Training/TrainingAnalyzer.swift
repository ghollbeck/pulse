import Foundation

/// Woran sich der Fortschritt einer Übung ablesen lässt. Ergibt sich aus dem,
/// was eingetragen wurde, nicht aus einer festen Zuordnung.
public enum ProgressMeasure: String, Codable, Sendable {
    case oneRepMax, weight, reps, distance, duration
}

public struct ExerciseProgress: Hashable, Identifiable, Sendable {
    public struct Point: Hashable, Sendable {
        public let day: String
        public let value: Double
    }

    public enum Trend: String, Sendable { case up, flat, down, new }

    public let key: String
    public let name: String
    public let muscle: MuscleGroup
    public let measure: ProgressMeasure
    /// Bester Wert je Trainingstag.
    public let points: [Point]
    public let trend: Trend
    /// Änderung der letzten drei Einheiten gegen die drei davor, in Prozent.
    public let change: Double?
    public let lastDay: String
    public let sessions: Int
    public let lastSets: String

    public var id: String { key }
    public var best: Double { points.map(\.value).max() ?? 0 }
    public var latest: Double { points.last?.value ?? 0 }
}

public struct GoalProgress: Hashable, Identifiable, Sendable {
    public let goal: TrainingGoal
    public let current: Double?
    public var id: String { goal.id }
    public var fraction: Double { current.map { min(1, max(0, $0 / max(goal.target, 0.001))) } ?? 0 }
}

/// Was die Trainingsseite gerade zeigt. Die Abschnitte und ihre Reihenfolge
/// ergeben sich aus den Einträgen.
public struct TrainingOverview: Sendable {
    public enum Section: String, Hashable, Sendable {
        case goals, records, week, muscles, exercises, cardio, volume, calendar, sessions
    }

    public struct Week: Hashable, Sendable {
        public let start: String
        public let sessions: Int
        public let sets: Int
        public let volume: Double
        public let cardioMeters: Double
        public let cardioSeconds: Double
    }

    public struct Muscle: Hashable, Identifiable, Sendable {
        public let group: MuscleGroup
        public let sets: Int
        /// Mittel der vier Wochen davor.
        public let usual: Double
        public let daysSince: Int?
        public var id: String { group.rawValue }
    }

    public enum Hint: Hashable, Sendable {
        case neglected(MuscleGroup, days: Int)
        case plateau(exercise: String, sessions: Int)
        case rising(exercise: String, percent: Double)
        case jump(percent: Double)
    }

    public let sections: [Section]
    /// Die letzten zwölf Wochen, älteste zuerst; die letzte läuft noch.
    public let weeks: [Week]
    public let muscles: [Muscle]
    public let strength: [ExerciseProgress]
    public let cardio: [ExerciseProgress]
    public let records: [TrainingRecord]
    public let goals: [GoalProgress]
    public let hints: [Hint]
    /// Sätze (oder Einheiten) je Tag für den Kalender.
    public let activity: [String: Int]
}

public enum TrainingAnalyzer {
    // MARK: - Übung

    static func measure(_ exercises: [LoggedExercise]) -> ProgressMeasure {
        let sets = exercises.flatMap(\.sets)
        func share(_ test: (TrainingSet) -> Bool) -> Double { Double(sets.filter(test).count) / Double(max(1, sets.count)) }
        if share({ $0.oneRepMax != nil }) >= 0.5 { return .oneRepMax }
        if share({ $0.weightKg != nil }) >= 0.5 { return .weight }
        if share({ $0.meters != nil }) >= 0.5 { return .distance }
        if share({ $0.reps != nil }) >= 0.5 { return .reps }
        return .duration
    }

    static func value(_ exercise: LoggedExercise, _ measure: ProgressMeasure) -> Double? {
        switch measure {
        case .oneRepMax: return exercise.bestOneRepMax
        case .weight: return exercise.sets.compactMap(\.weightKg).max()
        case .reps: return exercise.sets.compactMap(\.reps).max().map(Double.init)
        case .distance: return exercise.sets.compactMap(\.meters).max()
        case .duration: return exercise.sets.compactMap(\.seconds).max()
        }
    }

    public static func progress(of key: String, in workouts: [LoggedWorkout], language: PulseLanguage) -> ExerciseProgress? {
        let entries = workouts.flatMap { workout in workout.exercises.filter { $0.key == key }.map { (workout.day, $0) } }.sorted { $0.0 < $1.0 }
        guard let last = entries.last else { return nil }
        let measure = measure(entries.map(\.1))
        let byDay = Dictionary(grouping: entries, by: \.0)
        let points = byDay.keys.sorted().compactMap { day in
            byDay[day]!.compactMap { value($0.1, measure) }.max().map { ExerciseProgress.Point(day: day, value: $0) }
        }
        var trend = ExerciseProgress.Trend.new
        var change: Double?
        if points.count >= 4 {
            let recent = points.suffix(3).map(\.value), before = points.dropLast(3).suffix(3).map(\.value)
            let percent = (Stats.mean(recent) / max(Stats.mean(before), 0.001) - 1) * 100
            change = percent
            trend = percent > 2 ? .up : percent < -2 ? .down : .flat
        }
        return ExerciseProgress(
            key: key, name: ExerciseCatalog.label(key: key, fallback: last.1.name, language), muscle: last.1.muscle,
            measure: measure, points: points, trend: trend, change: change, lastDay: last.0, sessions: byDay.count,
            lastSets: last.1.summary(language)
        )
    }

    // MARK: - Bestwerte

    /// Neue Bestwerte dieser Einheit. Der allererste Eintrag einer Übung ist
    /// noch kein Rekord.
    public static func records(in workout: LoggedWorkout, all: [LoggedWorkout]) -> [TrainingRecord] {
        let earlier = all.filter { $0.id != workout.id && ($0.day, $0.time ?? "") < (workout.day, workout.time ?? "~") }
        return workout.exercises.flatMap { exercise -> [TrainingRecord] in
            let past = earlier.flatMap(\.exercises).filter { $0.key == exercise.key }
            guard !past.isEmpty else { return [] }
            func record(_ kind: TrainingRecord.Kind, _ value: (LoggedExercise) -> Double?) -> TrainingRecord? {
                guard let now = value(exercise), let best = past.compactMap(value).max(), now > best + 0.01 else { return nil }
                return TrainingRecord(exerciseKey: exercise.key, exerciseName: exercise.name, kind: kind, value: now, previous: best, day: workout.day)
            }
            if let weight = record(.weight, { $0.sets.compactMap(\.weightKg).max() }) { return [weight] }
            if let max = record(.oneRepMax, \.bestOneRepMax) { return [max] }
            if exercise.sets.allSatisfy({ $0.weightKg == nil }) {
                if let far = record(.distance, { $0.sets.compactMap(\.meters).max() }) { return [far] }
                if exercise.sets.allSatisfy({ $0.meters == nil }), let reps = record(.reps, { $0.sets.compactMap(\.reps).max().map(Double.init) }) { return [reps] }
            }
            return []
        }
    }

    // MARK: - Übersicht

    public static func monday(of day: String) -> String {
        guard let date = DayKey.date(from: day) else { return day }
        return DayKey.addDays(day, -((Calendar(identifier: .gregorian).component(.weekday, from: date) + 5) % 7))
    }

    public static func overview(_ log: TrainingLogData, today: String, language: PulseLanguage) -> TrainingOverview {
        let workouts = log.workouts.filter { $0.day <= today }
        let thisWeek = monday(of: today)
        let byWeek = Dictionary(grouping: workouts) { monday(of: $0.day) }
        let weeks = (0..<12).reversed().map { back -> TrainingOverview.Week in
            let start = DayKey.addDays(thisWeek, -7 * back)
            let list = byWeek[start] ?? []
            let cardio = list.flatMap(\.exercises).filter { $0.muscle == .cardio }.flatMap(\.sets)
            return .init(
                start: start, sessions: list.count,
                sets: list.flatMap(\.exercises).filter { $0.muscle != .cardio && $0.muscle != .mobility }.reduce(0) { $0 + $1.sets.count },
                volume: list.reduce(0) { $0 + $1.volume },
                cardioMeters: cardio.reduce(0) { $0 + ($1.meters ?? 0) }, cardioSeconds: cardio.reduce(0) { $0 + ($1.seconds ?? 0) }
            )
        }

        func sets(_ group: MuscleGroup, from: String, to: String) -> Int {
            workouts.filter { $0.day >= from && $0.day <= to }.flatMap(\.exercises).filter { $0.muscle == group }.reduce(0) { $0 + $1.sets.count }
        }
        let weekAgo = DayKey.addDays(today, -6)
        let muscles = MuscleGroup.strength.compactMap { group -> TrainingOverview.Muscle? in
            guard let last = workouts.last(where: { $0.exercises.contains { $0.muscle == group } })?.day else { return nil }
            return .init(group: group, sets: sets(group, from: weekAgo, to: today),
                         usual: Double(sets(group, from: DayKey.addDays(weekAgo, -28), to: DayKey.addDays(weekAgo, -1))) / 4,
                         daysSince: DayKey.distance(from: last, to: today))
        }

        let recentStart = DayKey.addDays(today, -56)
        let keys = Set(workouts.flatMap(\.exercises).map(\.key))
        // Oft und kürzlich Trainiertes zuerst.
        let progress = keys.compactMap { Self.progress(of: $0, in: workouts, language: language) }.map { item -> (ExerciseProgress, Double) in
            let recent = item.points.filter { $0.day >= recentStart }.count
            let age = Double(DayKey.distance(from: item.lastDay, to: today) ?? 0)
            return (item, Double(recent) - age / 14)
        }
        .sorted { ($0.1, $1.0.key) > ($1.1, $0.0.key) }.map(\.0)
        let strength = progress.filter { $0.muscle != .cardio && $0.muscle != .mobility }
        let cardio = progress.filter { $0.muscle == .cardio || $0.muscle == .mobility }

        let records = workouts.filter { $0.day >= DayKey.addDays(today, -27) }.flatMap { Self.records(in: $0, all: workouts) }.reversed()
        let goals = log.goals.map { goal -> GoalProgress in
            let exercises = workouts.filter { $0.day >= DayKey.addDays(today, -89) }.flatMap(\.exercises).filter { $0.key == goal.exerciseKey }
            let kind: ProgressMeasure = goal.kind == .oneRepMax ? .oneRepMax : goal.kind == .reps ? .reps : .distance
            return GoalProgress(goal: goal, current: exercises.compactMap { value($0, kind) }.max())
        }

        // Hinweise nur, wo genug Einträge dahinterstehen.
        var hints: [TrainingOverview.Hint] = []
        for item in strength where item.sessions >= 6 && item.lastDay >= DayKey.addDays(today, -21) {
            if item.trend == .flat, item.measure == .oneRepMax { hints.append(.plateau(exercise: item.name, sessions: 6)) }
            if item.trend == .up, let change = item.change { hints.append(.rising(exercise: item.name, percent: change)) }
        }
        for muscle in muscles where muscle.usual >= 3 {
            if let days = muscle.daysSince, days >= 9 { hints.append(.neglected(muscle.group, days: days)) }
        }
        let full = weeks.dropLast()
        if let last = full.last, last.volume > 0 {
            let before = full.dropLast().suffix(4).map(\.volume).filter { $0 > 0 }
            if before.count >= 3 {
                let change = (last.volume / Stats.mean(before) - 1) * 100
                if change > 40 { hints.append(.jump(percent: change)) }
            }
        }

        var sections: [TrainingOverview.Section] = []
        if !goals.isEmpty { sections.append(.goals) }
        if !workouts.isEmpty {
            sections.append(.week)
            if !records.isEmpty { sections.append(.records) }
            // Wer vor allem läuft, sieht Ausdauer zuerst.
            func count(_ list: [ExerciseProgress]) -> Int { list.reduce(0) { $0 + $1.points.filter { $0.day >= recentStart }.count } }
            let blocks: [TrainingOverview.Section] = strength.isEmpty ? [] : muscles.count >= 2 ? [.exercises, .muscles] : [.exercises]
            let endurance: [TrainingOverview.Section] = cardio.isEmpty ? [] : [.cardio]
            sections += count(cardio) > count(strength) ? endurance + blocks : blocks + endurance
            if weeks.filter({ $0.volume > 0 }).count >= 3 { sections.append(.volume) }
            if workouts.count >= 4 { sections.append(.calendar) }
            sections.append(.sessions)
        }
        return TrainingOverview(
            sections: sections, weeks: weeks, muscles: muscles, strength: strength, cardio: cardio,
            records: Array(records), goals: goals, hints: Array(hints.prefix(3)),
            activity: Dictionary(workouts.map { ($0.day, max(1, $0.setCount)) }, uniquingKeysWith: +)
        )
    }
}

/// Zwölf Wochen Beispieltraining für den Demo-Modus.
public enum DemoTraining {
    public static func make(today: String) -> TrainingLogData {
        var log = TrainingLogData(goals: [
            TrainingGoal(exerciseKey: "bench_press", exerciseName: "Bankdrücken", kind: .oneRepMax, target: 100, byDay: DayKey.addDays(today, 60)),
        ])
        func sets(_ count: Int, _ reps: Int, _ weight: Double?) -> [TrainingSet] {
            Array(repeating: TrainingSet(reps: reps, weightKg: weight), count: count)
        }
        func exercise(_ key: String, _ sets: [TrainingSet]) -> LoggedExercise {
            let entry = ExerciseCatalog.entry(for: key)!
            return LoggedExercise(name: entry.en, key: key, muscle: entry.muscle, sets: sets)
        }
        for back in stride(from: 82, through: 1, by: -1) {
            let day = DayKey.addDays(today, -back)
            let week = Double(82 - back) / 7
            func round(_ value: Double) -> Double { (value / 2.5).rounded() * 2.5 }
            var exercises: [LoggedExercise] = []
            switch back % 7 {
            case 1: exercises = [
                exercise("bench_press", sets(3, 8, round(60 + week * 1.4))), exercise("overhead_press", sets(3, 8, round(35 + week * 0.5))),
                exercise("triceps_pushdown", sets(3, 12, round(22 + week * 0.6))),
            ]
            case 3: exercises = [
                exercise("squat", sets(4, 6, round(80 + week * 2))), exercise("romanian_deadlift", sets(3, 8, round(70 + week * 1.2))),
                exercise("plank", [TrainingSet(seconds: 60 + week * 5), TrainingSet(seconds: 50 + week * 4)]),
            ]
            case 5: exercises = [
                exercise("pull_up", sets(3, 6 + Int(week / 3), nil)), exercise("barbell_row", sets(3, 10, 55)), exercise("biceps_curl", sets(3, 12, round(12 + week * 0.3))),
            ]
            case 6 where back % 2 == 0:
                let km = 5 + week * 0.3
                exercises = [exercise("running", [TrainingSet(seconds: km * (345 - week * 2), meters: km * 1000)])]
            default: continue
            }
            log.workouts.append(LoggedWorkout(day: day, time: "18:00", exercises: exercises, loggedAt: DayKey.date(from: day) ?? Date()))
        }
        return log
    }
}
