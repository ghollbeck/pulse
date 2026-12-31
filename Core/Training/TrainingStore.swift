import Foundation

public struct TrainingLogData: Codable, Hashable, Sendable {
    public var workouts: [LoggedWorkout]
    public var goals: [TrainingGoal]
    public init(workouts: [LoggedWorkout] = [], goals: [TrainingGoal] = []) {
        self.workouts = workouts
        self.goals = goals
    }
}

public enum TrainingLogError: Error { case unreadable, notSaved }

/// Trainingstagebuch in einer eigenen Datei; ein Sync fasst sie nie an.
/// Demo-Einträge liegen getrennt von echten.
public struct TrainingStore: Sendable {
    public let url: URL

    public init(directory: URL, demo: Bool) {
        url = directory.appendingPathComponent(demo ? "training-demo.json" : "training.json")
    }

    /// `nil`, wenn es noch keine Datei gibt. Eine unlesbare Datei ist ein
    /// Fehler und darf nicht mit einem leeren Tagebuch überschrieben werden.
    public func load() throws -> TrainingLogData? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        do { return try decoder.decode(TrainingLogData.self, from: Data(contentsOf: url)).knownExercises() } catch { throw TrainingLogError.unreadable }
    }

    public func save(_ data: TrainingLogData) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(data).write(to: url, options: .atomic)
    }

    public func wipe() { try? FileManager.default.removeItem(at: url) }
}

/// Zugriff der Coach-Werkzeuge auf das Tagebuch. Läuft über Closures, damit
/// eine Antwort sofort sieht, was sie selbst eben eingetragen hat.
public struct TrainingLogAccess: Sendable {
    public let read: @Sendable () async throws -> TrainingLogData
    /// Ändert und speichert in einem Schritt.
    public let update: @Sendable (@escaping @Sendable (inout TrainingLogData) throws -> Void) async throws -> Void

    public init(
        read: @escaping @Sendable () async throws -> TrainingLogData,
        update: @escaping @Sendable (@escaping @Sendable (inout TrainingLogData) throws -> Void) async throws -> Void
    ) {
        self.read = read
        self.update = update
    }
}

public extension TrainingLogData {
    /// Kennt der Katalog eine früher eigene Übung inzwischen, zählt sie dort mit.
    func knownExercises() -> TrainingLogData {
        var copy = self
        for w in copy.workouts.indices {
            for e in copy.workouts[w].exercises.indices where copy.workouts[w].exercises[e].key.hasPrefix("custom_") {
                guard let entry = ExerciseCatalog.entry(for: copy.workouts[w].exercises[e].name) else { continue }
                copy.workouts[w].exercises[e].key = entry.key
                copy.workouts[w].exercises[e].muscle = entry.muscle
            }
        }
        for g in copy.goals.indices where copy.goals[g].exerciseKey.hasPrefix("custom_") {
            copy.goals[g].exerciseKey = ExerciseCatalog.key(for: copy.goals[g].exerciseName)
        }
        return copy
    }

    /// Trägt ein. „Und danach noch 3 Sätze Kniebeugen“ gehört zur selben
    /// Einheit wie das, was in den letzten drei Stunden eingetragen wurde.
    @discardableResult
    mutating func add(_ new: LoggedWorkout) -> (workout: LoggedWorkout, merged: Bool) {
        if let index = workouts.lastIndex(where: { old in
            old.day == new.day && new.loggedAt.timeIntervalSince(old.loggedAt) < 3 * 3600
                && (new.time == nil || new.time == old.time) && (new.title == nil || new.title == old.title)
        }) {
            for exercise in new.exercises {
                if let known = workouts[index].exercises.firstIndex(where: { $0.key == exercise.key }) {
                    workouts[index].exercises[known].sets += exercise.sets
                } else {
                    workouts[index].exercises.append(exercise)
                }
            }
            if let note = new.note { workouts[index].note = [workouts[index].note, note].compactMap { $0 }.joined(separator: "\n") }
            workouts[index].loggedAt = new.loggedAt
            return (workouts[index], true)
        }
        workouts.append(new)
        sort()
        return (new, false)
    }

    /// Von Hand angelegt: immer eine eigene Einheit.
    mutating func insert(_ workout: LoggedWorkout) {
        workouts.append(workout)
        sort()
    }

    mutating func replace(_ workout: LoggedWorkout) {
        guard let index = workouts.firstIndex(where: { $0.id == workout.id }) else { return }
        workouts[index] = workout
        sort()
    }

    private mutating func sort() {
        workouts.sort { ($0.day, $0.time ?? "", $0.loggedAt) < ($1.day, $1.time ?? "", $1.loggedAt) }
    }
}
