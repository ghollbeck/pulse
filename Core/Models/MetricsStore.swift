import Foundation

/// JSON-basierter Speicher für alle Tagesdatensätze.
/// Wird von der App auf dem MainActor verwendet; die Sync-Engine liefert
/// fertige DayRecords, die hier zusammengeführt werden.
public final class MetricsStore {
    public private(set) var days: [String: DayRecord] = [:]
    public let fileURL: URL

    /// Messreihen liegen kompakt neben days.json und bleiben dauerhaft.
    private let archive: SampleArchive

    public init(directory: URL, filename: String = "days.json") {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.fileURL = directory.appendingPathComponent(filename)
        archive = SampleArchive(directory: directory.appendingPathComponent("samples", isDirectory: true))
        load()
    }

    public func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if var decoded = try? decoder.decode([String: DayRecord].self, from: data) {
            // Ältere Versionen hatten die Reihen in days.json; sie bleiben, bis
            // der nächste Speichervorgang sie ins Archiv übernimmt.
            archive.load(into: &decoded)
            // Ältere Versionen haben ungültige Messwerte mitgespeichert.
            days = Self.cleaned(decoded)
        }
    }

    @discardableResult
    public func save() -> Bool {
        // Erst das Archiv, dann days.json: Bricht es dazwischen ab, fehlt nichts.
        let archived = archive.save(days)
        var slim = days
        for key in archived {
            slim[key]?.hrSamples = []
            slim[key]?.hrvSamples = nil
            slim[key]?.stepSamples = nil
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(slim) else { return false }
        do {
            try data.write(to: fileURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    public func wipe() {
        days = [:]
        archive.wipe()
        try? FileManager.default.removeItem(at: fileURL)
    }

    // MARK: - Zugriff

    public func record(for key: String) -> DayRecord {
        days[key] ?? DayRecord(date: key)
    }

    public func upsert(_ record: DayRecord) {
        days[record.date] = record
    }

    public func update(_ key: String, _ mutate: (inout DayRecord) -> Void) {
        var record = record(for: key)
        mutate(&record)
        days[key] = record
    }

    public func merge(_ records: [DayRecord]) {
        for record in records {
            days[record.date] = record
        }
    }

    public func replaceAll(_ newDays: [String: DayRecord]) {
        days = Self.cleaned(newDays)
    }

    private static func cleaned(_ days: [String: DayRecord]) -> [String: DayRecord] {
        days.mapValues { record in
            var record = record
            record.removeInvalidValues()
            return record
        }
    }

    public var sortedKeys: [String] {
        days.keys.sorted()
    }

    /// Chronologische Records der letzten `count` Kalendertage bis `key` (inklusive).
    /// Fehlende Tage werden übersprungen.
    public func chronological(upTo key: String, count: Int) -> [DayRecord] {
        let start = DayKey.addDays(key, -(count - 1))
        return DayKey.keys(from: start, to: key).compactMap { days[$0] }
    }

    /// Records der `count` Tage VOR `key` (exklusive), chronologisch.
    public func history(before key: String, days count: Int) -> [DayRecord] {
        let end = DayKey.addDays(key, -1)
        let start = DayKey.addDays(key, -count)
        return DayKey.keys(from: start, to: end).compactMap { days[$0] }
    }
}
