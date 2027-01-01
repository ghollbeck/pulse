import Foundation

/// Kalorien, Eiweiß und Zucker. Zucker ist der gesamte Zucker wie auf der
/// Packung („davon Zucker“), auch der aus Obst und Milch.
public struct Nutrients: Codable, Hashable, Sendable {
    public var kcal: Double
    public var protein: Double
    public var sugar: Double

    public init(kcal: Double = 0, protein: Double = 0, sugar: Double = 0) {
        self.kcal = kcal
        self.protein = protein
        self.sugar = sugar
    }

    public static func + (a: Nutrients, b: Nutrients) -> Nutrients {
        Nutrients(kcal: a.kcal + b.kcal, protein: a.protein + b.protein, sugar: a.sugar + b.sugar)
    }

    public static func * (a: Nutrients, factor: Double) -> Nutrients {
        Nutrients(kcal: a.kcal * factor, protein: a.protein * factor, sugar: a.sugar * factor)
    }

    public subscript(_ nutrient: Nutrient) -> Double {
        switch nutrient {
        case .calories: return kcal
        case .protein: return protein
        case .sugar: return sugar
        }
    }

    /// Kalorien aus Eiweiß und Zucker können die Gesamtkalorien nicht
    /// übersteigen. Etwas Luft für gerundete Packungsangaben.
    public var isPlausible: Bool { protein * 4 + sugar * 4 <= kcal * 1.15 + 10 }
}

public enum Nutrient: String, CaseIterable, Identifiable, Hashable, Sendable {
    case calories, protein, sugar

    public var id: String { rawValue }
    public var unit: String { self == .calories ? "kcal" : "g" }
    /// Beim Zucker ist das Ziel eine Obergrenze.
    public var isLimit: Bool { self == .sugar }

    public func label(_ language: PulseLanguage) -> String {
        let de = language == .de
        switch self {
        case .calories: return de ? "Kalorien" : "Calories"
        case .protein: return de ? "Eiweiß" : "Protein"
        case .sugar: return de ? "Zucker" : "Sugar"
        }
    }
}

/// Etwas Gegessenes oder Getrunkenes. Die Werte gelten für die ganze Menge.
public struct FoodEntry: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    /// Kalendertag „YYYY-MM-DD“ und Uhrzeit „HH:MM“, wenn bekannt.
    public var day: String
    public var time: String?
    public var name: String
    /// Gramm oder Milliliter.
    public var grams: Double?
    public var nutrients: Nutrients
    /// Vom Coach geschätzt statt abgelesen.
    public var isEstimate: Bool
    public var loggedAt: Date

    public init(id: UUID = UUID(), day: String, time: String? = nil, name: String, grams: Double? = nil,
                nutrients: Nutrients, isEstimate: Bool = false, loggedAt: Date = Date()) {
        self.id = id
        self.day = day
        self.time = time
        self.name = name
        self.grams = grams
        self.nutrients = nutrients
        self.isEstimate = isEstimate
        self.loggedAt = loggedAt
    }

    /// Dieselbe Sache in anderer Menge.
    public func scaled(toGrams new: Double) -> FoodEntry {
        guard let grams, grams > 0, new > 0 else { return self }
        var copy = self
        copy.grams = new
        copy.nutrients = nutrients * (new / grams)
        return copy
    }
}

/// Eigene Tagesziele. Leere Felder folgen dem Profil.
public struct DietGoals: Codable, Hashable, Sendable {
    public var kcal: Double?
    public var protein: Double?
    public var sugar: Double?

    public init(kcal: Double? = nil, protein: Double? = nil, sugar: Double? = nil) {
        self.kcal = kcal
        self.protein = protein
        self.sugar = sugar
    }

    /// Referenzwert der EU für gesamten Zucker am Tag.
    public static let sugarReference = 90.0

    /// Ruheumsatz nach Mifflin-St Jeor mal 1,5 für einen normal aktiven Tag,
    /// 1,6 g Eiweiß je kg Körpergewicht. Ausgangspunkt, kein Ernährungsplan.
    public static func suggested(age: Int, sex: BiologicalSex, heightCm: Double, weightKg: Double) -> Nutrients {
        let offset: Double
        switch sex {
        case .male: offset = 5
        case .female: offset = -161
        default: offset = -78
        }
        let resting = 10 * weightKg + 6.25 * heightCm - 5 * Double(age) + offset
        return Nutrients(
            kcal: max(1200, (resting * 1.5 / 50).rounded() * 50),
            protein: max(40, (weightKg * 1.6 / 5).rounded() * 5),
            sugar: sugarReference
        )
    }

    public func resolved(_ suggested: Nutrients) -> Nutrients {
        Nutrients(kcal: kcal ?? suggested.kcal, protein: protein ?? suggested.protein, sugar: sugar ?? suggested.sugar)
    }
}

public struct DietLogData: Codable, Hashable, Sendable {
    public var entries: [FoodEntry]
    public var goals: DietGoals

    public init(entries: [FoodEntry] = [], goals: DietGoals = DietGoals()) {
        self.entries = entries
        self.goals = goals
    }

    public func entries(on day: String) -> [FoodEntry] { entries.filter { $0.day == day } }

    public func total(on day: String) -> Nutrients { entries(on: day).reduce(Nutrients()) { $0 + $1.nutrients } }

    /// Summe je Tag. Tage ohne Eintrag fehlen: nicht eingetragen heißt nicht
    /// „nichts gegessen“.
    public func totals(from start: String, to end: String) -> [(day: String, total: Nutrients)] {
        var sums: [String: Nutrients] = [:]
        for entry in entries where entry.day >= start && entry.day <= end { sums[entry.day, default: Nutrients()] = sums[entry.day, default: Nutrients()] + entry.nutrients }
        return sums.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    /// Schnitt der eingetragenen Tage im Zeitraum.
    public func average(from start: String, to end: String) -> Nutrients? {
        let days = totals(from: start, to: end)
        guard !days.isEmpty else { return nil }
        return days.reduce(Nutrients()) { $0 + $1.total } * (1 / Double(days.count))
    }

    /// Zuletzt und oft Gegessenes, je Name einmal mit der letzten Menge.
    public func favourites(limit: Int = 12) -> [FoodEntry] {
        var latest: [String: FoodEntry] = [:]
        var count: [String: Int] = [:]
        for entry in entries {
            let key = FoodCatalog.normalized(entry.name)
            count[key, default: 0] += 1
            if (latest[key]?.loggedAt ?? .distantPast) <= entry.loggedAt { latest[key] = entry }
        }
        return latest.sorted {
            let a = count[$0.key] ?? 0, b = count[$1.key] ?? 0
            if a != b { return a > b }
            return ($0.value.loggedAt, $1.key) > ($1.value.loggedAt, $0.key)
        }.prefix(limit).map(\.value)
    }

    public mutating func add(_ new: [FoodEntry]) {
        entries += new
        sort()
    }

    /// Ersetzt den Eintrag oder legt ihn an.
    public mutating func upsert(_ entry: FoodEntry) {
        if let index = entries.firstIndex(where: { $0.id == entry.id }) { entries[index] = entry } else { entries.append(entry) }
        sort()
    }

    private mutating func sort() {
        entries.sort { ($0.day, $0.time ?? "", $0.loggedAt) < ($1.day, $1.time ?? "", $1.loggedAt) }
    }
}

public enum DietLogError: Error { case unreadable, notSaved }

/// Ernährungstagebuch in einer eigenen Datei, Demo getrennt von echt.
public struct DietStore: Sendable {
    public let url: URL

    public init(directory: URL, demo: Bool) {
        url = directory.appendingPathComponent(demo ? "diet-demo.json" : "diet.json")
    }

    /// `nil` ohne Datei. Eine unlesbare Datei ist ein Fehler und wird nie
    /// überschrieben.
    public func load() throws -> DietLogData? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        do { return try decoder.decode(DietLogData.self, from: Data(contentsOf: url)) } catch { throw DietLogError.unreadable }
    }

    public func save(_ data: DietLogData) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(data).write(to: url, options: .atomic)
    }

    public func wipe() { try? FileManager.default.removeItem(at: url) }
}

/// Erfundene Einträge für den Demo-Modus.
public enum DemoDiet {
    public static func make(today: String) -> DietLogData {
        let meals: [[(String, String, Double)]] = [
            [("08:10", "oats", 60), ("08:10", "milk", 200), ("12:45", "chicken_breast", 180), ("12:45", "rice", 220), ("16:00", "apple", 180), ("19:30", "salmon", 150), ("19:30", "potatoes", 250)],
            [("08:30", "skyr", 250), ("08:30", "banana", 120), ("13:00", "pasta_bolognese", 400), ("16:20", "chocolate_milk", 40), ("20:00", "bread_wholegrain", 100), ("20:00", "gouda", 50)],
            [("09:00", "egg", 120), ("09:00", "bread_wholegrain", 100), ("13:15", "doner", 380), ("15:30", "cola", 330), ("19:45", "lentils", 250), ("19:45", "feta", 60)],
            [("07:50", "granola", 70), ("07:50", "yogurt", 200), ("12:30", "beef_steak", 200), ("12:30", "broccoli", 200), ("17:00", "whey", 30), ("20:10", "pizza_margherita", 350)],
        ]
        var entries: [FoodEntry] = []
        for back in 0..<28 where back % 9 != 5 {
            let day = DayKey.addDays(today, -back)
            let plan = back == 0 ? Array(meals[0].prefix(5)) : meals[back % meals.count]
            for (time, id, grams) in plan {
                guard let food = FoodCatalog.all.first(where: { $0.id == id }) else { continue }
                entries.append(food.entry(grams: grams * (back % 3 == 1 ? 1.15 : 1), day: day, time: time, language: PulseLanguage.current,
                                          loggedAt: (DayKey.date(from: day) ?? Date()).addingTimeInterval(12 * 3600)))
            }
        }
        var data = DietLogData()
        data.add(entries)
        return data
    }
}
