import Foundation
@testable import PulseCore

// Tests für den Fitness-Tab: Sportarten, zusammengeführte Einheiten, Kurven.

func fitnessTests() {
    section("Fitness: Google-Felder")
    let point: [String: Any] = ["name": "users/me/x/1", "exercise": [
        "interval": ["startTime": "2026-05-04T16:00:00Z", "endTime": "2026-05-04T17:00:00Z"],
        "exerciseType": "BASKETBALL", "displayName": "Basketball",
        "metricsSummary": ["caloriesKcal": 512.5, "averageHeartRateBeatsPerMinute": "141", "distanceMillimeters": 4_200_000],
    ] as [String: Any]]
    let parsed = HealthAPIClient.parseExercise(point)
    check(parsed?.name == "Basketball" && parsed?.type == "BASKETBALL", "Sportart gelesen")
    check(parsed?.averageHR == 141 && parsed?.calories == 512.5 && parsed?.distanceMeters == 4200, "Puls, Kalorien und Strecke gelesen")
    let old = try? JSONDecoder().decode(Workout.self, from: Data(#"{"id":"a","name":"Workout","start":0,"end":60}"#.utf8))
    check(old != nil && old?.type == nil, "Ältere Einträge bleiben lesbar")

    section("Fitness: Sportarten")
    let names: [(String, Sport)] = [
        ("STRENGTH_TRAINING", .gym), ("Krafttraining", .gym), ("WEIGHTLIFTING", .gym), ("RUNNING", .running), ("Langer Lauf", .running),
        ("TREADMILL_WALK", .walking), ("POWER_WALKING", .walking), ("TREADMILL", .running), ("BIKING", .cycling), ("Radtour", .cycling),
        ("BASKETBALL", .basketball), ("TABLE_TENNIS", .tennis), ("ROWING_MACHINE", .rowing), ("Fußball", .soccer), ("Intervalle", .hiit),
        ("YOGA_POWER", .yoga), ("STAIRCLIMBER", .cardio), ("WORKOUT", .other), ("Workout", .other), ("", .other),
    ]
    for (name, sport) in names { check(Sport(named: name) == sport, "\(name) → \(sport)") }

    section("Fitness: Nichts doppelt")
    let day = "2026-05-04"
    let midnight = DayKey.date(from: day)!
    func at(_ hour: Double) -> Date { midnight.addingTimeInterval(hour * 3600) }
    func watch(_ type: String?, _ from: Double, _ to: Double, id: String = UUID().uuidString) -> Workout {
        Workout(id: id, name: "Workout", start: at(from), end: at(to), averageHR: 130, strain: 9, type: type)
    }
    func item(_ name: String, _ sets: [TrainingSet]) -> LoggedExercise {
        LoggedExercise(name: name, key: ExerciseCatalog.key(for: name), muscle: ExerciseCatalog.entry(for: name)?.muscle ?? .fullBody, sets: sets)
    }
    let bench = item("Bench press", [TrainingSet(reps: 5, weightKg: 50)])
    let run = item("Running", [TrainingSet(seconds: 1500, meters: 5000)])
    func build(_ workouts: [Workout], _ log: [LoggedWorkout] = [], _ ticks: Set<JournalFactor> = []) -> [FitnessSession] {
        var record = DayRecord(date: day)
        record.workouts = workouts
        return FitnessSessions.build(days: [day: record], log: log, journal: [day: JournalEntry(date: day, factors: ticks)], today: day)
    }
    let gym = watch("STRENGTH_TRAINING", 18, 19)
    var list = build([gym], [LoggedWorkout(day: day, exercises: [bench])], [.gym])
    check(list.count == 1 && list[0].logged != nil && list[0].start == at(18) && list[0].totalMinutes == 60, "Uhr, Eintrag und Häkchen sind eine Einheit")
    list = build([watch(nil, 18, 19)], [], [.basketball])
    check(list.count == 1 && list[0].sports == [.basketball] && list[0].start == at(18), "Häkchen benennt ein unbekanntes Workout")
    list = build([gym, watch("RUNNING", 19.1, 19.6)], [LoggedWorkout(day: day, time: "18:05", exercises: [bench, run])], [.gym, .cardio])
    check(list.count == 1 && list[0].sports == [.gym, .running] && list[0].end == at(19.6), "Gym und Lauf hintereinander: einmal hingegangen")
    check(list[0].meters[.running] == 5000 && abs((list[0].minutes[.running] ?? 0) - 30) < 0.01, "Strecke aus dem Eintrag, Zeit von der Uhr")
    list = build([gym], [LoggedWorkout(day: day, exercises: [bench, run])])
    check(list.count == 1 && list[0].totalMinutes == 60 && list[0].minutes[.running] == 25, "Lauf innerhalb der Gym-Aufzeichnung verlängert sie nicht")
    list = build([watch("RUNNING", 7, 7.5)], [LoggedWorkout(day: day, time: "18:00", exercises: [run])])
    check(list.count == 2, "Morgens und abends laufen sind zwei Einheiten")
    list = build([watch("RUNNING", 7, 7.5)], [LoggedWorkout(day: day, exercises: [bench])])
    check(list.count == 2 && list.contains { $0.sports == [.gym] && $0.start == nil }, "Lauf wird nicht zum Krafttraining")
    list = build([watch("BASKETBALL", 18, 19), watch(nil, 18.05, 19)])
    check(list.count == 1 && list[0].sports == [.basketball], "Doppelte Aufzeichnung zählt einmal")
    list = build([watch("WALKING", 12, 12.3)], [], [.cardio])
    check(list.count == 2 && list.filter(\.isTraining).count == 1, "Ein Spaziergang ist kein Training und kein Ausdauer-Häkchen")
    list = build([], [], [.gym, .basketball])
    check(list.count == 2 && list.allSatisfy { $0.start == nil && $0.totalMinutes == nil }, "Nur Häkchen: Tag ohne erfundene Uhrzeit")
    check(build([gym], [], [.exercised]).count == 1 && build([], [], [.exercised]).count == 1, "Altes „Trainiert“ zählt nur allein")
    check(build([Workout(id: "x", name: "", start: at(3), end: at(2))]).isEmpty, "Kaputte Zeiten fallen weg")

    section("Fitness: Kurven")
    let today = "2026-06-28"
    let runs = (0..<8).map { index in
        LoggedWorkout(day: DayKey.addDays("2026-05-05", index * 7), time: "18:30", exercises: [item("Running", [TrainingSet(seconds: 1800 - Double(index) * 30, meters: 5000)])])
    }
    let sessions = FitnessSessions.build(days: [:], log: runs, journal: [:], today: today)
    let curves = FitnessCurves.curves(sessions, sport: .running, today: today)
    let pace = curves.first { $0.measure == .pace }
    check(curves.first?.measure == .sessions && curves.first?.points.count == 8 && curves.first?.points.allSatisfy { $0.value == 1 } == true, "Einheiten je Woche")
    check(pace?.points.first?.value == 360 && (pace?.change ?? 0) < 0, "Pace in Sekunden je Kilometer, wird schneller")
    check(!curves.contains { $0.measure == .heartRate }, "Ohne Puls keine Pulskurve")
    check(FitnessCurves.curves(sessions, sport: .basketball, today: today).isEmpty, "Unbenutzte Sportart: keine Kurve")
    let gap = FitnessSessions.build(days: [:], log: [runs[0], runs[3]], journal: [:], today: today)
    check(FitnessCurves.curves(gap, sport: nil, today: today).first?.points.map(\.value).prefix(4) == [1, 0, 0, 1], "Wochen ohne Sport stehen als Null in der Kurve")
    let rhythm = TrainingRhythm(sessions)
    check(rhythm?.weekdays == [3] && rhythm?.hour == 18.5, "Meistens dienstags um 18:30")
    check(TrainingRhythm(Array(sessions.prefix(3))) == nil, "Unter vier Einheiten keine Aussage")
    let demo = DemoTraining.make(today: today)
    let strength = FitnessCurves.curves(exercise: "bench_press", in: demo.workouts)
    check(strength.map(\.measure) == [.oneRepMax, .weight, .reps, .volume] && strength[0].change ?? 0 > 0, "Kurven einer Übung")

    var legacy = TrainingLogData(workouts: [LoggedWorkout(day: day, exercises: [LoggedExercise(name: "Basketball", key: "custom_basketball", muscle: .fullBody, sets: [TrainingSet(seconds: 3600)])])])
    legacy = legacy.knownExercises()
    check(legacy.workouts[0].exercises[0].key == "basketball" && Sport(legacy.workouts[0].exercises[0]) == .basketball, "Früher eigene Übung zählt jetzt als Basketball")
}
