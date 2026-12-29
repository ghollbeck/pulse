import Foundation

// Werkzeuge für das Trainingstagebuch.

private let setFields: [CoachParameter] = [
    CoachParameter("sets", .integer, "Number of identical sets, 1 to 30."),
    CoachParameter("reps", .integer, "Repetitions per set, or null.", optional: true),
    CoachParameter("weight_kg", .number, "Weight in kg as the user states it, converted from lb if needed. null for bodyweight or if not said.", optional: true),
    CoachParameter("seconds", .number, "Duration per set in seconds, or null.", optional: true),
    CoachParameter("distance_m", .number, "Distance per set in metres, or null.", optional: true),
]

private let exerciseList = CoachParameter("exercises", .list([
    CoachParameter("name", .string, "Common name of the exercise in the user's language."),
    CoachParameter("muscle_group", .oneOf(MuscleGroup.allCases.map(\.rawValue)), "Main muscle group, or cardio / mobility."),
    CoachParameter("set_groups", .list(setFields), "Identical sets together: 3x8 at 60 kg is one entry with sets 3. Different weights or reps are separate entries."),
]), "1 to 30 exercises.")

private let timeParameter = CoachParameter("time", .string, "Local start time HH:MM if the user said it, otherwise null.", optional: true)
private let workoutTitle = CoachParameter("title", .string, "Name of the session if the user gave one, otherwise null.", optional: true)
private let workoutNote = CoachParameter("note", .string, "How it felt, pain, equipment, if said. Otherwise null.", optional: true)

private func parseExercises(_ arguments: CoachArguments) throws -> [LoggedExercise] {
    try arguments.list("exercises", 1...30).map { item in
        let name = try item.required("name", limit: 60)
        let sets = try item.list("set_groups", 1...30).flatMap { group -> [TrainingSet] in
            let count = try group.integer("sets", in: 1...30, default: 1)
            let reps = try group.integer("reps", in: 1...1000, default: 0)
            func positive(_ field: String, _ limit: Double) throws -> Double? {
                guard let value = group.number(field), value != 0 else { return nil }
                guard value > 0, value <= limit else { throw CoachToolError("\(field) must be between 0 and \(Int(limit)).") }
                return value
            }
            let set = TrainingSet(reps: reps == 0 ? nil : reps, weightKg: try positive("weight_kg", 700),
                                  seconds: try positive("seconds", 86_400), meters: try positive("distance_m", 500_000))
            guard set != TrainingSet() else {
                throw CoachToolError("\(name): a set needs reps, a duration or a distance. Ask the user if it is missing.")
            }
            return Array(repeating: set, count: count)
        }
        guard sets.count <= 60 else { throw CoachToolError("\(name): too many sets.") }
        let known = ExerciseCatalog.entry(for: name)
        return LoggedExercise(name: name, key: ExerciseCatalog.key(for: name), muscle: known?.muscle ?? item.value("muscle_group", default: .fullBody), sets: sets)
    }
}

private func parseTime(_ arguments: CoachArguments) throws -> String? {
    guard let text = arguments.text("time", limit: 5) else { return nil }
    guard text.wholeMatch(of: #/([01]\d|2[0-3]):[0-5]\d/#) != nil else { throw CoachToolError("time must be HH:MM.") }
    return text
}

private func workoutJSON(_ workout: LoggedWorkout) -> JSONValue {
    [
        "workout_id": .string(workout.id.uuidString), "date": .string(workout.day), "time": .optional(workout.time),
        "title": .optional(workout.title), "note": .optional(workout.note), "volume_kg": .rounded(workout.volume),
        "exercises": .array(workout.exercises.map { exercise in [
            "name": .string(exercise.name), "muscle_group": .string(exercise.muscle.rawValue),
            "sets": .array(exercise.sets.map { set in
                var fields: [String: JSONValue] = [:]
                if let reps = set.reps { fields["reps"] = .number(Double(reps)) }
                if let weight = set.weightKg { fields["kg"] = .rounded(weight, 2) }
                if let seconds = set.seconds { fields["s"] = .rounded(seconds) }
                if let meters = set.meters { fields["m"] = .rounded(meters) }
                return .object(fields)
            }),
            "est_1rm_kg": .rounded(exercise.bestOneRepMax, 1),
        ] }),
    ]
}

private func recordJSON(_ record: TrainingRecord) -> JSONValue {
    ["exercise": .string(record.exerciseName), "kind": .string(record.kind.rawValue), "date": .string(record.day),
     "value": .rounded(record.value, 1), "previous": .rounded(record.previous, 1)]
}

public struct TrainingTools {
    /// Alle Werkzeuge rund ums Tagebuch.
    public static func all(_ log: TrainingLogAccess) -> [any CoachTool] {
        [LogWorkoutTool(log: log), TrainingLogTool(log: log), ExerciseProgressTool(log: log), TrainingOverviewTool(log: log),
         UpdateWorkoutTool(log: log), DeleteWorkoutTool(log: log), TrainingGoalTool(log: log)]
    }
}

struct LogWorkoutTool: CoachTool {
    let log: TrainingLogAccess
    let namespace = CoachNamespace.training
    let name = "log_workout"
    let isSequential = true
    let description = "Save training the user says they did. Call it right away when they report exercises, sets, reps, kg, time or distance, without asking for confirmation. Only save what they said; never guess weights or reps. If reps or duration are missing entirely, ask. Entries within three hours on the same day join one session. A confirmation card with the values and new records is shown."
    let parameters: [CoachParameter] = [
        CoachParameter("date", .string, "Day of the training, YYYY-MM-DD. Today unless the user says otherwise."),
        timeParameter, workoutTitle, exerciseList, workoutNote,
    ]

    func activity(_ arguments: CoachArguments, _ language: PulseLanguage) -> String {
        CoachFormat.activity(language == .de ? "Training eintragen" : "Logging your training", CoachFormat.day(arguments.string("date"), language))
    }

    func run(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> JSONValue { try await output(arguments, snapshot).json }

    func output(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> CoachToolOutput {
        let day = try arguments.day("date")
        guard day <= snapshot.today else { throw CoachToolError("Training in the future cannot be logged.") }
        let workout = LoggedWorkout(day: day, time: try parseTime(arguments), title: arguments.text("title", limit: 60),
                                    exercises: try parseExercises(arguments), note: arguments.text("note", limit: 500))
        try await log.update { $0.add(workout) }
        let all = try await log.read().workouts
        // Bei einer zusammengelegten Einheit trägt der ältere Eintrag die Übungen.
        let keys = Set(workout.exercises.map(\.key))
        guard let saved = all.first(where: { $0.id == workout.id })
            ?? all.filter({ $0.day == day && keys.isSubset(of: Set($0.exercises.map(\.key))) }).max(by: { $0.loggedAt < $1.loggedAt }) else {
            throw CoachToolError("The entry was not saved.")
        }
        let records = TrainingAnalyzer.records(in: saved, all: all).filter { keys.contains($0.exerciseKey) }
        return CoachToolOutput(
            ["saved": true, "session": workoutJSON(saved), "new_records": .array(records.map(recordJSON))],
            card: .workout(WorkoutCard(workout: saved, change: .added, records: records))
        )
    }

    func standingContext(_ snapshot: CoachSnapshot) -> String? {
        """
        # Training log
        The user tracks strength and other training by telling you what they did. Log it at once with log_workout, then confirm in one short sentence and, if useful, one remark on progress (check get_exercise_progress). "3x8 60" means 3 sets of 8 reps with 60 kg. This diary is separate from get_workouts, which holds sessions recorded by the watch with heart rate; combine both when you analyse training. Estimated 1RM uses the Epley formula. Never log anything the user only plans or asks about, and never log the same training twice.
        """
    }
}

struct TrainingLogTool: CoachTool {
    let log: TrainingLogAccess
    let namespace = CoachNamespace.training
    let name = "get_training_log"
    let description = "Logged training sessions with every set in a date range (max 200 days), newest last. Also the way to find a workout_id."
    let parameters: [CoachParameter] = [.startDate, .endDate, CoachParameter("exercise", .string, "Only this exercise, or null for all.", optional: true)]

    func activity(_ arguments: CoachArguments, _ language: PulseLanguage) -> String {
        CoachFormat.activity(language == .de ? "Trainingstagebuch ansehen" : "Looking at your training log", CoachFormat.span(arguments, language))
    }

    func run(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> JSONValue {
        let range = try arguments.range(maxDays: 200)
        let key = arguments.text("exercise").map(ExerciseCatalog.key(for:))
        let list = try await log.read().workouts.filter { $0.day >= range.start && $0.day <= range.end }.compactMap { workout -> LoggedWorkout? in
            guard let key else { return workout }
            var workout = workout
            workout.exercises.removeAll { $0.key != key }
            return workout.exercises.isEmpty ? nil : workout
        }
        return ["total": .number(Double(list.count)), "sessions": .array(list.suffix(60).map(workoutJSON))]
    }
}

struct ExerciseProgressTool: CoachTool {
    let log: TrainingLogAccess
    let namespace = CoachNamespace.training
    let name = "get_exercise_progress"
    let description = "Progress of one exercise over all entries: best value per training day (estimated 1RM, weight, reps, distance or duration, whichever fits), trend and last sets. Without an exercise it lists all exercises with their trend."
    let parameters: [CoachParameter] = [CoachParameter("exercise", .string, "Name of the exercise, or null for all.", optional: true)]

    func activity(_ arguments: CoachArguments, _ language: PulseLanguage) -> String {
        CoachFormat.activity(language == .de ? "Fortschritt berechnen" : "Calculating your progress", arguments.text("exercise") ?? "")
    }

    func run(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> JSONValue {
        let workouts = try await log.read().workouts
        func json(_ item: ExerciseProgress, points: Bool) -> JSONValue {
            var fields: [String: JSONValue] = [
                "exercise": .string(item.name), "muscle_group": .string(item.muscle.rawValue), "measure": .string(item.measure.rawValue),
                "sessions": .number(Double(item.sessions)), "best": .rounded(item.best, 1), "latest": .rounded(item.latest, 1),
                "trend": .string(item.trend.rawValue), "change_pct_last3_vs_previous3": .rounded(item.change, 1), "last_day": .string(item.lastDay),
                "last_sets": .string(item.lastSets),
            ]
            if points { fields["points"] = .array(item.points.suffix(120).map { [.string($0.day), .rounded($0.value, 1)] }) }
            return .object(fields)
        }
        if let name = arguments.text("exercise") {
            guard let item = TrainingAnalyzer.progress(of: ExerciseCatalog.key(for: name), in: workouts, language: snapshot.language) else {
                let known = Set(workouts.flatMap(\.exercises).map(\.name)).sorted().prefix(60).joined(separator: ", ")
                return ["error": .string("No entries for \(name)."), "logged_exercises": .string(known)]
            }
            return json(item, points: true)
        }
        let keys = Set(workouts.flatMap(\.exercises).map(\.key)).sorted()
        return ["exercises": .array(keys.compactMap { TrainingAnalyzer.progress(of: $0, in: workouts, language: snapshot.language) }.prefix(80).map { json($0, points: false) })]
    }
}

struct TrainingOverviewTool: CoachTool {
    let log: TrainingLogAccess
    let namespace = CoachNamespace.training
    let name = "get_training_overview"
    let description = "Training summary: sessions, sets, volume and cardio per week for 12 weeks, sets per muscle group in the last 7 days against the usual, records of the last 4 weeks and goals. Start here to analyse training or plan the next session."
    let parameters: [CoachParameter] = []

    func activity(_ arguments: CoachArguments, _ language: PulseLanguage) -> String {
        language == .de ? "Training auswerten" : "Analysing your training"
    }

    func run(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> JSONValue {
        let overview = TrainingAnalyzer.overview(try await log.read(), today: snapshot.today, language: snapshot.language)
        return [
            "week_columns": ["week_starting", "sessions", "strength_sets", "volume_kg", "cardio_km", "cardio_min"],
            "weeks": .array(overview.weeks.map {
                [.string($0.start), .number(Double($0.sessions)), .number(Double($0.sets)), .rounded($0.volume), .rounded($0.cardioMeters / 1000, 1), .rounded($0.cardioSeconds / 60)]
            }),
            "muscle_groups": .array(overview.muscles.map {
                ["group": .string($0.group.rawValue), "sets_last_7_days": .number(Double($0.sets)), "usual_sets_per_week": .rounded($0.usual, 1),
                 "days_since": $0.daysSince.map { .number(Double($0)) } ?? .null]
            }),
            "records_last_4_weeks": .array(overview.records.map(recordJSON)),
            "goals": .array(overview.goals.map {
                ["exercise": .string($0.goal.exerciseName), "kind": .string($0.goal.kind.rawValue), "target": .rounded($0.goal.target, 1),
                 "best_last_90_days": .rounded($0.current, 1), "by": .optional($0.goal.byDay)]
            }),
            "note": "The current week is still in progress.",
        ]
    }
}

struct UpdateWorkoutTool: CoachTool {
    let log: TrainingLogAccess
    let namespace = CoachNamespace.training
    let name = "update_logged_workout"
    let isSequential = true
    let description = "Correct a logged session when the user says something was wrong. Replaces the whole session, so pass every exercise that should remain."
    let parameters: [CoachParameter] = [
        CoachParameter("workout_id", .string, "From get_training_log or the logging result."),
        CoachParameter("date", .string, "Day, YYYY-MM-DD."), timeParameter, workoutTitle, exerciseList, workoutNote,
    ]

    func activity(_ arguments: CoachArguments, _ language: PulseLanguage) -> String {
        CoachFormat.activity(language == .de ? "Eintrag korrigieren" : "Correcting an entry", CoachFormat.day(arguments.string("date"), language))
    }

    func run(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> JSONValue { try await output(arguments, snapshot).json }

    func output(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> CoachToolOutput {
        let old = try await find(arguments, log)
        let day = try arguments.day("date")
        guard day <= snapshot.today else { throw CoachToolError("Training in the future cannot be logged.") }
        let new = LoggedWorkout(id: old.id, day: day, time: try parseTime(arguments), title: arguments.text("title", limit: 60),
                                exercises: try parseExercises(arguments), note: arguments.text("note", limit: 500), loggedAt: old.loggedAt)
        try await log.update { $0.replace(new) }
        let records = TrainingAnalyzer.records(in: new, all: try await log.read().workouts)
        return CoachToolOutput(["saved": true, "session": workoutJSON(new)], card: .workout(WorkoutCard(workout: new, change: .updated, records: records)))
    }
}

private func find(_ arguments: CoachArguments, _ log: TrainingLogAccess) async throws -> LoggedWorkout {
    guard let id = arguments.string("workout_id").flatMap(UUID.init(uuidString:)),
          let workout = try await log.read().workouts.first(where: { $0.id == id }) else {
        throw CoachToolError("No session with this workout_id. Look it up with get_training_log.")
    }
    return workout
}

struct DeleteWorkoutTool: CoachTool {
    let log: TrainingLogAccess
    let namespace = CoachNamespace.training
    let name = "delete_logged_workout"
    let isSequential = true
    let description = "Delete one logged session. Only when the user clearly asks to delete it."
    let parameters: [CoachParameter] = [CoachParameter("workout_id", .string, "From get_training_log or the logging result.")]

    func activity(_ arguments: CoachArguments, _ language: PulseLanguage) -> String {
        language == .de ? "Eintrag löschen" : "Deleting an entry"
    }

    func run(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> JSONValue {
        let workout = try await find(arguments, log)
        try await log.update { data in data.workouts.removeAll { $0.id == workout.id } }
        return ["deleted": workoutJSON(workout)]
    }
}

struct TrainingGoalTool: CoachTool {
    let log: TrainingLogAccess
    let namespace = CoachNamespace.training
    let name = "set_training_goal"
    let isSequential = true
    let description = "Set or replace the goal for one exercise; it appears with a progress bar in the training overview. target null removes the goal. Only when the user wants it."
    let parameters: [CoachParameter] = [
        CoachParameter("exercise", .string, "Name of the exercise."),
        CoachParameter("kind", .oneOf(TrainingGoal.Kind.allCases.map(\.rawValue)), "What the target means."),
        CoachParameter("target", .number, "Target value, or null to remove the goal.", optional: true),
        CoachParameter("by_date", .string, "Until when, YYYY-MM-DD, or null.", optional: true),
    ]

    func activity(_ arguments: CoachArguments, _ language: PulseLanguage) -> String {
        CoachFormat.activity(language == .de ? "Ziel setzen" : "Setting a goal", arguments.text("exercise") ?? "")
    }

    func run(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> JSONValue {
        let name = try arguments.required("exercise", limit: 60)
        let key = ExerciseCatalog.key(for: name)
        var goal: TrainingGoal?
        if let target = arguments.number("target") {
            guard target > 0, target < 1_000_000 else { throw CoachToolError("target must be above 0.") }
            goal = TrainingGoal(exerciseKey: key, exerciseName: name, kind: arguments.value("kind", default: .oneRepMax), target: target,
                                byDay: arguments.text("by_date") == nil ? nil : try arguments.day("by_date"))
        }
        let new = goal
        try await log.update { data in
            data.goals.removeAll { $0.exerciseKey == key }
            if let new { data.goals.append(new) }
        }
        return ["saved": true, "goal": goal == nil ? "removed" : "set"]
    }
}
