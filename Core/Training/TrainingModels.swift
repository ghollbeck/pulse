import Foundation

public enum MuscleGroup: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case chest, back, shoulders, arms, legs, glutes, core
    case fullBody = "full_body"
    case cardio, mobility

    public var id: String { rawValue }

    /// Gruppen, deren Sätze pro Woche sich vergleichen lassen.
    public static let strength: [MuscleGroup] = [.chest, .back, .shoulders, .arms, .legs, .glutes, .core]

    public func label(_ language: PulseLanguage) -> String {
        let de = language == .de
        switch self {
        case .chest: return de ? "Brust" : "Chest"
        case .back: return de ? "Rücken" : "Back"
        case .shoulders: return de ? "Schultern" : "Shoulders"
        case .arms: return de ? "Arme" : "Arms"
        case .legs: return de ? "Beine" : "Legs"
        case .glutes: return de ? "Gesäß" : "Glutes"
        case .core: return de ? "Rumpf" : "Core"
        case .fullBody: return de ? "Ganzkörper" : "Full body"
        case .cardio: return de ? "Ausdauer" : "Cardio"
        case .mobility: return de ? "Beweglichkeit" : "Mobility"
        }
    }
}

/// Ein Satz. Nur was gesagt wurde, ist gefüllt; nichts wird geraten.
public struct TrainingSet: Codable, Hashable, Sendable {
    public var reps: Int?
    /// Zusatzgewicht; bei Übungen mit dem Körpergewicht leer.
    public var weightKg: Double?
    public var seconds: Double?
    public var meters: Double?

    public init(reps: Int? = nil, weightKg: Double? = nil, seconds: Double? = nil, meters: Double? = nil) {
        self.reps = reps
        self.weightKg = weightKg
        self.seconds = seconds
        self.meters = meters
    }

    public var volume: Double { Double(reps ?? 0) * (weightKg ?? 0) }

    /// Geschätztes Maximum für eine Wiederholung (Epley). Über 12
    /// Wiederholungen wird die Formel unbrauchbar.
    public var oneRepMax: Double? {
        guard let reps, let weightKg, weightKg > 0, (1...12).contains(reps) else { return nil }
        return reps == 1 ? weightKg : weightKg * (1 + Double(reps) / 30)
    }
}

public struct LoggedExercise: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// Gleich für „Bankdrücken“ und „bench press“, siehe `ExerciseCatalog`.
    public var key: String
    public var muscle: MuscleGroup
    public var sets: [TrainingSet]

    public init(id: UUID = UUID(), name: String, key: String, muscle: MuscleGroup, sets: [TrainingSet]) {
        self.id = id
        self.name = name
        self.key = key
        self.muscle = muscle
        self.sets = sets
    }

    public var volume: Double { sets.reduce(0) { $0 + $1.volume } }
    public var bestOneRepMax: Double? { sets.compactMap(\.oneRepMax).max() }

    /// „3 × 8 · 80 kg“, ungleiche Sätze einzeln.
    public func summary(_ language: PulseLanguage) -> String {
        var groups: [(set: TrainingSet, count: Int)] = []
        for set in sets {
            if groups.last?.set == set { groups[groups.count - 1].count += 1 } else { groups.append((set, 1)) }
        }
        return groups.map { set, count in
            var parts: [String] = []
            if let reps = set.reps { parts.append("\(count) × \(reps)") } else if count > 1 { parts.append("\(count) ×") }
            if let weight = set.weightKg { parts.append("\(TrainingFormat.number(weight, language)) kg") }
            if let meters = set.meters {
                parts.append(meters >= 1000 ? "\(TrainingFormat.number(meters / 1000, language, 2)) km" : "\(Int(meters.rounded())) m")
            }
            if let seconds = set.seconds { parts.append(TrainingFormat.duration(seconds)) }
            return parts.joined(separator: " · ")
        }
        .joined(separator: ", ")
    }
}

public struct LoggedWorkout: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    /// Kalendertag „YYYY-MM-DD“ und, wenn genannt, die Uhrzeit.
    public var day: String
    public var time: String?
    public var title: String?
    public var exercises: [LoggedExercise]
    public var note: String?
    public var loggedAt: Date

    public init(id: UUID = UUID(), day: String, time: String? = nil, title: String? = nil,
                exercises: [LoggedExercise], note: String? = nil, loggedAt: Date = Date()) {
        self.id = id
        self.day = day
        self.time = time
        self.title = title
        self.exercises = exercises
        self.note = note
        self.loggedAt = loggedAt
    }

    public var volume: Double { exercises.reduce(0) { $0 + $1.volume } }
    public var setCount: Int { exercises.reduce(0) { $0 + $1.sets.count } }

    /// Eigener Titel oder die trainierten Gruppen.
    public func displayTitle(_ language: PulseLanguage) -> String {
        if let title, !title.isEmpty { return title }
        var seen: [MuscleGroup] = []
        for exercise in exercises where !seen.contains(exercise.muscle) { seen.append(exercise.muscle) }
        if seen.count > 3 { return MuscleGroup.fullBody.label(language) }
        return seen.map { $0.label(language) }.joined(separator: " · ")
    }
}

public struct TrainingGoal: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// Geschätztes Maximum in kg, Wiederholungen am Stück, Meter am Stück.
        case oneRepMax = "one_rep_max_kg"
        case reps
        case distance = "distance_m"
    }

    public var exerciseKey: String
    public var exerciseName: String
    public var kind: Kind
    public var target: Double
    public var byDay: String?
    public var id: String { exerciseKey }

    public init(exerciseKey: String, exerciseName: String, kind: Kind, target: Double, byDay: String? = nil) {
        self.exerciseKey = exerciseKey
        self.exerciseName = exerciseName
        self.kind = kind
        self.target = target
        self.byDay = byDay
    }
}

/// Neuer Bestwert gegenüber allem, was vorher eingetragen war.
public struct TrainingRecord: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case weight, oneRepMax, reps, distance }
    public let exerciseKey: String
    public let exerciseName: String
    public let kind: Kind
    public let value: Double
    public let previous: Double
    public let day: String
}

public enum TrainingFormat {
    public static func number(_ value: Double, _ language: PulseLanguage, _ digits: Int = 1) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: language.localeIdentifier)
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = digits
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    public static func duration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total) s" }
        if total >= 3600 { return String(format: "%d:%02d:%02d h", total / 3600, total % 3600 / 60, total % 60) }
        return total % 60 == 0 ? "\(total / 60) min" : String(format: "%d:%02d min", total / 60, total % 60)
    }
}
