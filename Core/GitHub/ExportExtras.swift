import Foundation

/// Eine Datei neben den Tagesdateien: Wege, Tageskurven, Journal, Termine.
/// Immer CSV mit einem eindeutigen, sortierbaren Schlüssel in der ersten Spalte.
public struct ExportExtra: Sendable {
    public let path: String
    /// Ändert sich mit dem Inhalt. Erspart es, unveränderte Dateien zu erzeugen.
    public let source: String
    /// Ab diesem Schlüssel gilt nur der lokale Stand (gelöschte Termine
    /// verschwinden). Ohne Angabe geht im Repository nie eine Zeile verloren.
    public var replacesFrom: String?
    let content: @Sendable () -> String

    public init(path: String, source: String, replacesFrom: String? = nil, content: @escaping @Sendable () -> String) {
        self.path = path
        self.source = source
        self.replacesFrom = replacesFrom
        self.content = content
    }

    /// Führt Zeilen nach Schlüssel zusammen, lokale gewinnen.
    public static func merge(remote: String, local: String, replacesFrom: String?) -> String {
        var remoteLines = remote.split(separator: "\n").map(String.init)
        var localLines = local.split(separator: "\n").map(String.init)
        guard let header = localLines.first else { return remote }
        localLines.removeFirst()
        // Anderer Aufbau: Die alte Fassung bleibt in der Git-Historie.
        guard remoteLines.first == header else { return local }
        remoteLines.removeFirst()

        func key(_ line: String) -> String { String(line.prefix { $0 != "," }) }
        var rows: [String: String] = [:]
        for line in remoteLines {
            let key = key(line)
            if let replacesFrom, key >= replacesFrom { continue }
            rows[key] = line
        }
        for line in localLines { rows[key(line)] = line }
        return ([header] + rows.sorted { $0.key < $1.key }.map(\.value)).joined(separator: "\n") + "\n"
    }
}

public enum ExportExtras {
    private static func stamp(_ date: Date, fraction: Bool = false) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = fraction ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private static func path(_ folder: String, _ key: String) -> String {
        "data/\(folder)/\(key.prefix(4))/\(key).csv"
    }

    private static func number(_ value: Double?, _ digits: Int) -> String {
        guard let value, value.isFinite else { return "" }
        return String(format: "%.\(digits)f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    /// Texte in Anführungszeichen; Zeilenumbrüche würden das Zusammenführen stören.
    static func quoted(_ text: String) -> String {
        let plain = text.components(separatedBy: .newlines).joined(separator: " ")
        return "\"" + plain.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Aufgezeichnete Wege, eine Datei je Tag. Punkte aus Google Maps stehen ohne
    /// Genauigkeit und Tempo darin, Google liefert beides nicht.
    public static func routes(_ store: TrackStore) -> [ExportExtra] {
        store.dayKeys.map { key in
            ExportExtra(path: path("routes", key), source: store.trackFingerprint(for: key)) {
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                let rows = store.points(for: key).map { point in
                    [
                        formatter.string(from: point.t), number(point.lat, 6), number(point.lon, 6),
                        number(point.accuracy, 1), number(point.speed, 2), number(point.altitude, 1),
                    ].joined(separator: ",")
                }
                let imported = store.imported(for: key).flatMap(\.nodes).map { node in
                    "\(formatter.string(from: node.t)),\(number(node.lat, 6)),\(number(node.lon, 6)),,,"
                }
                return (["time_utc,latitude,longitude,accuracy_m,speed_mps,altitude_m"] + (rows + imported).sorted()).joined(separator: "\n") + "\n"
            }
        }
    }

    /// Stress und Body Battery je 5 Minuten. Tage ohne Kurve fehlen, statt eine
    /// vollständige Datei im Repository zu leeren.
    public static func vitals(_ vitals: [String: VitalsDay]) -> [ExportExtra] {
        vitals.sorted { $0.key < $1.key }.compactMap { key, day in
            guard !day.curve.isEmpty else { return nil }
            let formatter = ISO8601DateFormatter()
            let rows = day.curve.map { point in
                [formatter.string(from: point.t), number(point.stress, 0), number(point.battery, 0), point.state.rawValue].joined(separator: ",")
            }
            let text = (["time_utc,stress,body_battery,state"] + rows).joined(separator: "\n") + "\n"
            return ExportExtra(path: path("vitals", key), source: sha256(Data(text.utf8))) { text }
        }
    }

    public static func journal(_ entries: [String: JournalEntry]) -> ExportExtra? {
        let rows = entries.values.filter { !$0.isEmpty }.sorted { $0.date < $1.date }.map { entry in
            "\(entry.date),\(entry.tokens.joined(separator: ";"))"
        }
        guard !rows.isEmpty else { return nil }
        let text = (["date,factors"] + rows).joined(separator: "\n") + "\n"
        // Ausgetragene Tage sollen auch auf GitHub verschwinden.
        return ExportExtra(path: "data/journal.csv", source: sha256(Data(text.utf8)), replacesFrom: entries.keys.min()) { text }
    }

    /// Trainingstagebuch, eine Zeile je Satz.
    public static func training(_ log: TrainingLogData) -> ExportExtra? {
        guard let first = log.workouts.map(\.day).min() else { return nil }
        let rows = log.workouts.flatMap { workout in
            workout.exercises.enumerated().flatMap { index, exercise in
                (exercise.sets.isEmpty ? [TrainingSet()] : exercise.sets).enumerated().map { number, set in
                    [
                        "\(workout.day)_\(workout.id.uuidString.prefix(8))_\(String(format: "%02d_%02d", index + 1, number + 1))",
                        workout.day, workout.time ?? "", quoted(workout.title ?? ""), quoted(exercise.name), exercise.key, exercise.muscle.rawValue,
                        "\(number + 1)", set.reps.map(String.init) ?? "", Self.number(set.weightKg, 2), Self.number(set.seconds, 0), Self.number(set.meters, 0),
                        quoted(workout.note ?? ""),
                    ].joined(separator: ",")
                }
            }
        }
        let text = (["key,date,time,title,exercise,exercise_key,muscle_group,set,reps,weight_kg,seconds,distance_m,note"] + rows).joined(separator: "\n") + "\n"
        return ExportExtra(path: "data/training_log.csv", source: sha256(Data(text.utf8)), replacesFrom: first) { text }
    }

    /// Ernährungstagebuch, eine Zeile je Lebensmittel.
    public static func diet(_ log: DietLogData) -> ExportExtra? {
        guard let first = log.entries.map(\.day).min() else { return nil }
        let rows = log.entries.map { entry in
            [
                "\(entry.day)_\(entry.id.uuidString.prefix(8))", entry.day, entry.time ?? "", quoted(entry.name), number(entry.grams, 0),
                number(entry.nutrients.kcal, 0), number(entry.nutrients.protein, 1), number(entry.nutrients.sugar, 1), entry.isEstimate ? "true" : "false",
            ].joined(separator: ",")
        }
        let text = (["key,date,time,food,grams,kcal,protein_g,sugar_g,estimated"] + rows).joined(separator: "\n") + "\n"
        return ExportExtra(path: "data/food_log.csv", source: sha256(Data(text.utf8)), replacesFrom: first) { text }
    }

    public static func calendar(_ events: [CalendarEvent], impacts: [String: EventImpact]) -> ExportExtra? {
        let sorted = events.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
        guard let first = sorted.first else { return nil }
        let rows = sorted.map { event -> String in
            let impact = impacts[event.id]
            return [
                "\(stamp(event.start))_\(sha256(Data(event.id.utf8)).prefix(8))", stamp(event.start), stamp(event.end),
                event.isAllDay ? "true" : "false", quoted(event.title),
                number(impact?.mean, 0), number(impact?.peak, 0), number(impact?.before, 0), number(impact?.baseline, 0),
            ].joined(separator: ",")
        }
        let text = (["key,start_utc,end_utc,all_day,title,hr_mean_bpm,hr_peak_bpm,hr_15min_before_bpm,hr_usual_bpm"] + rows).joined(separator: "\n") + "\n"
        return ExportExtra(path: "data/calendar.csv", source: sha256(Data(text.utf8)), replacesFrom: stamp(first.start)) { text }
    }
}
