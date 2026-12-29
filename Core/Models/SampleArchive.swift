import Foundation

/// Messreihen (Puls, HRV, Schritte) je Tag in einer kompakten Binärdatei statt
/// in days.json. Ein Tag Minutenpuls braucht so rund 12 kB, deshalb dürfen die
/// Werte dauerhaft bleiben.
final class SampleArchive {
    private static let magic = Array("PLS1".utf8)
    private static let missing = UInt32.max

    private let directory: URL
    /// Inhalt der Dateien beim letzten Lesen oder Schreiben.
    private var signatures: [String: Int] = [:]

    init(directory: URL) {
        self.directory = directory
    }

    private func url(_ key: String) -> URL { directory.appendingPathComponent(key + ".bin") }

    // MARK: Lesen

    func load(into days: inout [String: DayRecord]) {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "bin" {
            let key = file.deletingPathExtension().lastPathComponent
            guard var record = days[key], let data = try? Data(contentsOf: file) else { continue }
            guard Self.decode(data, into: &record) else { continue }
            days[key] = record
            signatures[key] = Self.signature(record)
        }
    }

    // MARK: Schreiben

    /// Schreibt geänderte Tage. Liefert die Tage, deren Datei jetzt vollständig
    /// ist: Nur bei ihnen dürfen die Reihen in days.json fehlen.
    func save(_ days: [String: DayRecord]) -> Set<String> {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var stored = Set<String>()
        stored.reserveCapacity(days.count)
        for (key, record) in days {
            let signature = Self.signature(record)
            if signatures[key] == signature {
                stored.insert(key)
                continue
            }
            if Self.isEmpty(record) {
                if signatures[key] != nil { try? FileManager.default.removeItem(at: url(key)) }
                signatures[key] = nil
                continue
            }
            guard (try? Self.encode(record).write(to: url(key), options: .atomic)) != nil else { continue }
            signatures[key] = signature
            stored.insert(key)
        }
        for key in signatures.keys where days[key] == nil {
            try? FileManager.default.removeItem(at: url(key))
            signatures[key] = nil
        }
        return stored
    }

    func wipe() {
        signatures = [:]
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: Format

    static func isEmpty(_ record: DayRecord) -> Bool {
        record.hrSamples.isEmpty && record.hrvSamples == nil && record.stepSamples == nil
    }

    private static func signature(_ record: DayRecord) -> Int {
        var hasher = Hasher()
        hasher.combine(record.hrSamples)
        hasher.combine(record.hrvSamples)
        hasher.combine(record.stepSamples)
        return hasher.finalize()
    }

    static func encode(_ record: DayRecord) -> Data {
        let hr = record.hrSamples.map { ($0.t.timeIntervalSince1970, $0.bpm) }
        let hrv = record.hrvSamples?.map { ($0.t.timeIntervalSince1970, $0.rmssd) }
        let steps = record.stepSamples?.map { ($0.t.timeIntervalSince1970, $0.count) }
        // Volle Sekunden wie bisher in der JSON-Datei.
        let base = ((hr + (hrv ?? []) + (steps ?? [])).map(\.0).min() ?? 0).rounded(.down)

        var bytes = magic
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
        }
        append(Int64(base))
        for series in [Optional(hr), hrv, steps] {
            guard let series else {
                append(missing)
                continue
            }
            append(UInt32(series.count))
            for (t, value) in series {
                append(UInt32(max(0, min(4_000_000_000, (t - base).rounded(.down)))))
                append(Float32(value).bitPattern)
            }
        }
        return Data(bytes)
    }

    /// false bei beschädigter Datei; der Tag bleibt dann, wie er war.
    static func decode(_ data: Data, into record: inout DayRecord) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            var offset = 0
            func read<T: FixedWidthInteger>(_: T.Type) -> T? {
                let size = MemoryLayout<T>.size
                guard offset + size <= raw.count else { return nil }
                defer { offset += size }
                return T(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: T.self))
            }
            guard raw.count >= 12, Array(raw[0..<4]) == magic else { return false }
            offset = 4
            guard let base = read(Int64.self).map(Double.init) else { return false }

            func series() -> [(Date, Double)]?? {
                guard let count = read(UInt32.self) else { return .none }
                if count == missing { return .some(nil) }
                guard Int(count) <= (raw.count - offset) / 8 else { return .none }
                var values: [(Date, Double)] = []
                values.reserveCapacity(Int(count))
                for _ in 0..<count {
                    guard let dt = read(UInt32.self), let bits = read(UInt32.self) else { return .none }
                    // Kürzeste Dezimalzahl, damit 83,6 nicht als 83,59999 zurückkommt.
                    let value = (Double(Float32(bitPattern: bits)) * 1000).rounded() / 1000
                    values.append((Date(timeIntervalSince1970: base + Double(dt)), value))
                }
                return .some(values)
            }
            guard let hr = series(), let hrv = series(), let steps = series() else { return false }
            record.hrSamples = (hr ?? []).map { HRSample(t: $0.0, bpm: $0.1) }
            record.hrvSamples = hrv?.map { HRVSample(t: $0.0, rmssd: $0.1) }
            record.stepSamples = steps?.map { StepSample(t: $0.0, count: $0.1) }
            return true
        }
    }
}
