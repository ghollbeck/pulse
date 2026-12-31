import Foundation

// Werkzeuge für das Ernährungstagebuch.

/// Zugriff der Coach-Werkzeuge auf das Tagebuch, siehe `TrainingLogAccess`.
public struct DietLogAccess: Sendable {
    public let read: @Sendable () async throws -> DietLogData
    /// Ändert und speichert in einem Schritt.
    public let update: @Sendable (@escaping @Sendable (inout DietLogData) throws -> Void) async throws -> Void

    public init(
        read: @escaping @Sendable () async throws -> DietLogData,
        update: @escaping @Sendable (@escaping @Sendable (inout DietLogData) throws -> Void) async throws -> Void
    ) {
        self.read = read
        self.update = update
    }
}

public enum DietTools {
    public static func all(_ log: DietLogAccess) -> [any CoachTool] {
        [LogFoodTool(log: log), FoodLogTool(log: log), UpdateFoodTool(log: log), DeleteFoodTool(log: log)]
    }
}

private let foodFields: [CoachParameter] = [
    CoachParameter("name", .string, "Short name of the food or drink in the user's language."),
    CoachParameter("grams", .number, "Amount eaten in g or ml, estimated from the portion if not said. null if unclear.", optional: true),
    CoachParameter("kcal", .number, "Calories of the whole amount."),
    CoachParameter("protein_g", .number, "Protein of the whole amount in g."),
    CoachParameter("sugar_g", .number, "Total sugar of the whole amount in g, as on a food label, including sugar from fruit and milk."),
    CoachParameter("from_label", .boolean, "true only if the user gave the values themselves, false if you estimated them."),
]

private let timeField = CoachParameter("time", .string, "Local time HH:MM if the user said or implied it, otherwise null.", optional: true)

private func parseFood(_ item: CoachArguments, day: String, time: String?) throws -> FoodEntry {
    let name = try item.required("name", limit: 80)
    func value(_ field: String, _ limit: Double) throws -> Double {
        guard let value = item.number(field), value >= 0, value <= limit else { throw CoachToolError("\(name): \(field) must be between 0 and \(Int(limit)).") }
        return value
    }
    let nutrients = Nutrients(kcal: try value("kcal", 10_000), protein: try value("protein_g", 1000), sugar: try value("sugar_g", 2000))
    guard nutrients.isPlausible else {
        throw CoachToolError("\(name): protein and sugar have 4 kcal per gram, so kcal is too low for these values. Check them.")
    }
    var grams: Double?
    if let amount = item.number("grams"), amount != 0 {
        guard amount > 0, amount <= 10_000 else { throw CoachToolError("\(name): grams must be between 0 and 10000.") }
        grams = amount
    }
    return FoodEntry(day: day, time: time, name: name, grams: grams, nutrients: nutrients, isEstimate: item.values["from_label"] != .bool(true))
}

private func parseTime(_ arguments: CoachArguments) throws -> String? {
    guard let text = arguments.text("time", limit: 5) else { return nil }
    guard text.wholeMatch(of: #/([01]\d|2[0-3]):[0-5]\d/#) != nil else { throw CoachToolError("time must be HH:MM.") }
    return text
}

private func pastDay(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) throws -> String {
    let day = try arguments.day("date")
    guard day <= snapshot.today else { throw CoachToolError("Food in the future cannot be logged.") }
    return day
}

private func json(_ nutrients: Nutrients) -> JSONValue {
    ["kcal": .rounded(nutrients.kcal), "protein_g": .rounded(nutrients.protein, 1), "sugar_g": .rounded(nutrients.sugar, 1)]
}

private func json(_ entry: FoodEntry) -> JSONValue {
    ["food_id": .string(entry.id.uuidString), "date": .string(entry.day), "time": .optional(entry.time), "name": .string(entry.name),
     "grams": .rounded(entry.grams), "values": json(entry.nutrients), "estimated": .bool(entry.isEstimate)]
}

private func targets(_ data: DietLogData, _ snapshot: CoachSnapshot) -> Nutrients {
    data.goals.resolved(DietGoals.suggested(
        age: snapshot.profile.age, sex: snapshot.profile.sex, heightCm: snapshot.profile.heightCm, weightKg: snapshot.profile.weightKg
    ))
}

private func find(_ arguments: CoachArguments, _ log: DietLogAccess) async throws -> FoodEntry {
    guard let id = arguments.string("food_id").flatMap(UUID.init(uuidString:)),
          let entry = try await log.read().entries.first(where: { $0.id == id }) else {
        throw CoachToolError("No entry with this food_id. Look it up with get_food_log.")
    }
    return entry
}

struct LogFoodTool: CoachTool {
    let log: DietLogAccess
    let namespace = CoachNamespace.diet
    let name = "log_food"
    let isSequential = true
    let description = "Save food and drinks the user says they had. Call it right away without asking for confirmation. Estimate calories, protein and sugar from typical values and normal portions; use the user's own values when given. One item per food, so a meal is several items. Ask only if you cannot tell what it was. A card with the values is shown."
    let parameters: [CoachParameter] = [
        CoachParameter("date", .string, "Day it was eaten, YYYY-MM-DD. Today unless the user says otherwise."), timeField,
        CoachParameter("items", .list(foodFields), "1 to 30 foods or drinks."),
    ]

    func activity(_ arguments: CoachArguments, _ language: PulseLanguage) -> String {
        CoachFormat.activity(language == .de ? "Essen eintragen" : "Logging your food", CoachFormat.day(arguments.string("date"), language))
    }

    func run(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> JSONValue { try await output(arguments, snapshot).json }

    func output(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> CoachToolOutput {
        let day = try pastDay(arguments, snapshot)
        let time = try parseTime(arguments)
        let entries = try arguments.list("items", 1...30).map { try parseFood($0, day: day, time: time) }
        try await log.update { $0.add(entries) }
        let data = try await log.read()
        let total = data.total(on: day), goal = targets(data, snapshot)
        return CoachToolOutput(
            ["saved": true, "entries": .array(entries.map { json($0) }), "day_total": json(total), "daily_goals": json(goal)],
            card: .food(FoodCard(entries: entries, change: .added, dayTotal: total, goals: goal))
        )
    }

    func standingContext(_ snapshot: CoachSnapshot) -> String? {
        """
        # Food log
        The user tracks food by telling you what they ate or drank. Log it at once with log_food, then confirm in one short sentence, with a remark on what is left for the day if useful. Your values are estimates; say so briefly when the portion was unclear. Sugar means total sugar as on a label, and its goal is an upper limit. Days without entries were not tracked, which does not mean nothing was eaten. Never log food the user only plans or asks about, and never log the same meal twice. Do not moralise about food.
        """
    }
}

struct FoodLogTool: CoachTool {
    let log: DietLogAccess
    let namespace = CoachNamespace.diet
    let name = "get_food_log"
    let description = "Calories, protein and sugar per tracked day in a date range (max 200 days) with the daily goals, plus the single entries of the last 14 days of the range. Also the way to find a food_id."
    let parameters: [CoachParameter] = [.startDate, .endDate]

    func activity(_ arguments: CoachArguments, _ language: PulseLanguage) -> String {
        CoachFormat.activity(language == .de ? "Ernährung ansehen" : "Looking at your food log", CoachFormat.span(arguments, language))
    }

    func run(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> JSONValue {
        let range = try arguments.range(maxDays: 200)
        let data = try await log.read()
        let from = max(range.start, DayKey.addDays(range.end, -13))
        return [
            "day_columns": ["date", "kcal", "protein_g", "sugar_g"],
            "days": .array(data.totals(from: range.start, to: range.end).map {
                [.string($0.day), .rounded($0.total.kcal), .rounded($0.total.protein, 1), .rounded($0.total.sugar, 1)]
            }),
            "daily_goals": json(targets(data, snapshot)),
            "entries": .array(data.entries.filter { $0.day >= from && $0.day <= range.end }.suffix(150).map { json($0) }),
            "note": "Days without entries are missing. Today is still in progress.",
        ]
    }
}

struct UpdateFoodTool: CoachTool {
    let log: DietLogAccess
    let namespace = CoachNamespace.diet
    let name = "update_food_entry"
    let isSequential = true
    let description = "Correct one logged food when the user says something was wrong. Replaces the whole entry."
    let parameters: [CoachParameter] = [
        CoachParameter("food_id", .string, "From get_food_log or the logging result."),
        CoachParameter("date", .string, "Day, YYYY-MM-DD."), timeField,
    ] + foodFields

    func activity(_ arguments: CoachArguments, _ language: PulseLanguage) -> String {
        CoachFormat.activity(language == .de ? "Eintrag korrigieren" : "Correcting an entry", arguments.text("name", limit: 40) ?? "")
    }

    func run(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> JSONValue { try await output(arguments, snapshot).json }

    func output(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> CoachToolOutput {
        let old = try await find(arguments, log)
        var new = try parseFood(arguments, day: try pastDay(arguments, snapshot), time: try parseTime(arguments) ?? old.time)
        new.id = old.id
        new.loggedAt = old.loggedAt
        let entry = new
        try await log.update { $0.upsert(entry) }
        let data = try await log.read()
        let total = data.total(on: entry.day), goal = targets(data, snapshot)
        return CoachToolOutput(["saved": true, "entry": json(entry), "day_total": json(total)],
                               card: .food(FoodCard(entries: [entry], change: .updated, dayTotal: total, goals: goal)))
    }
}

struct DeleteFoodTool: CoachTool {
    let log: DietLogAccess
    let namespace = CoachNamespace.diet
    let name = "delete_food_entry"
    let isSequential = true
    let description = "Delete one logged food. Only when the user clearly asks to delete it."
    let parameters: [CoachParameter] = [CoachParameter("food_id", .string, "From get_food_log or the logging result.")]

    func activity(_ arguments: CoachArguments, _ language: PulseLanguage) -> String {
        language == .de ? "Eintrag löschen" : "Deleting an entry"
    }

    func run(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> JSONValue {
        let entry = try await find(arguments, log)
        try await log.update { data in data.entries.removeAll { $0.id == entry.id } }
        return ["deleted": json(entry)]
    }
}
