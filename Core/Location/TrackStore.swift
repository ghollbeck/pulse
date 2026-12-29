import Foundation

/// Speicher für GPS-Spuren: je Kalendertag eine Textdatei, an die nur angehängt
/// wird. Zeile: Unixzeit,Breite,Länge,Genauigkeit,Geschwindigkeit[,Höhe]
/// (Geschwindigkeit ggf. leer). Das sechste Feld gibt es erst seit der Höhenkarte
/// und nur mit gemessener Höhe; Zeilen mit fünf Feldern bleiben gültig.
/// Bleibt ausschließlich auf dem Gerät. Aus Google Maps übernommene Tage liegen
/// getrennt daneben, damit sie sich ersetzen und entfernen lassen.
public final class TrackStore: @unchecked Sendable {
    private static let trackExtension = "track"
    private static let pulseExtension = "pulse"
    private static let importExtension = "import"

    private let directory: URL
    private let lock = NSLock()
    private var keys: Set<String> = []
    /// Tagesgrenzen des zuletzt beschriebenen Tages, spart den DateFormatter je Punkt.
    private var currentDay: (key: String, start: Date, end: Date)?

    public init(directory: URL) {
        self.directory = directory.appendingPathComponent("Tracks", isDirectory: true)
        createDirectory()
        let files = (try? FileManager.default.contentsOfDirectory(
            at: self.directory, includingPropertiesForKeys: [.fileSizeKey]
        )) ?? []
        for file in files where [Self.trackExtension, Self.importExtension].contains(file.pathExtension) {
            let key = file.deletingPathExtension().lastPathComponent
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            if Self.isValid(key), size > 0 { keys.insert(key) }
        }
    }

    // MARK: - Punkte

    /// Hängt Punkte an die Datei ihres lokalen Kalendertags an. Reihenfolge und
    /// Duplikate sind egal, das Laden räumt auf. Unbrauchbare Punkte werden ignoriert.
    @discardableResult
    public func append(_ points: [TrackPoint]) -> Bool {
        lock.withLock {
            var lines: [String: [UInt8]] = [:]
            for point in points {
                guard let key = dayKey(for: point) else { continue }
                Self.encode(point, into: &lines[key, default: []])
            }
            var ok = true
            for (key, bytes) in lines {
                if Self.appendBytes(bytes, to: url(key, Self.trackExtension)) {
                    keys.insert(key)
                } else {
                    ok = false
                }
            }
            return ok
        }
    }

    /// Alle Punkte des Tages, chronologisch und ohne Duplikate.
    public func points(for dayKey: String) -> [TrackPoint] {
        guard let data = read(dayKey, Self.trackExtension) else { return [] }
        var result: [TrackPoint] = []
        result.reserveCapacity(data.count / 40)
        Self.parseLines(data) { fields in
            guard fields.count == 5 || fields.count == 6,
                  let t = fields[0], let lat = fields[1], let lon = fields[2], let accuracy = fields[3],
                  abs(lat) <= 90, abs(lon) <= 180 else { return }
            result.append(TrackPoint(
                t: Date(timeIntervalSince1970: t), lat: lat, lon: lon, accuracy: accuracy, speed: fields[4],
                altitude: fields.count == 6 ? fields[5] : nil
            ))
        }
        if zip(result, result.dropFirst()).contains(where: { $0.t >= $1.t }) {
            result.sort { ($0.t, $0.accuracy) < ($1.t, $1.accuracy) }
            var unique: [TrackPoint] = []
            unique.reserveCapacity(result.count)
            for point in result where unique.last?.t != point.t { unique.append(point) }
            return unique
        }
        return result
    }

    /// Tage mit Spur, aufsteigend.
    public var dayKeys: [String] {
        lock.withLock { keys }.sorted()
    }

    // MARK: - Import

    /// Ersetzt die importierten Abschnitte dieser Tage. Eigene Aufzeichnungen bleiben unberührt.
    @discardableResult
    public func saveImport(_ days: [String: [ImportedSegment]]) -> Bool {
        var ok = true
        for (key, segments) in days where Self.isValid(key) && !segments.isEmpty {
            lock.withLock {
                guard let data = try? JSONEncoder().encode(segments),
                      (try? data.write(to: url(key, Self.importExtension), options: Self.writingOptions)) != nil else {
                    ok = false
                    return
                }
                keys.insert(key)
            }
        }
        return ok
    }

    public func imported(for dayKey: String) -> [ImportedSegment] {
        guard let data = read(dayKey, Self.importExtension),
              let segments = try? JSONDecoder().decode([ImportedSegment].self, from: data) else { return [] }
        return segments.filter(\.isUsable)
    }

    /// Tage mit importierten Wegen, aufsteigend.
    public var importedDayKeys: [String] { files(Self.importExtension) }

    /// Erster Tag, den Pulse selbst aufgezeichnet hat.
    public var firstRecordedDay: String? { files(Self.trackExtension).first }

    public func removeImport() {
        for key in importedDayKeys {
            lock.withLock {
                try? FileManager.default.removeItem(at: url(key, Self.importExtension))
                guard !exists(key, Self.trackExtension), !exists(key, Self.importExtension) else { return }
                try? FileManager.default.removeItem(at: url(key, Self.pulseExtension))
                keys.remove(key)
            }
        }
    }

    private func files(_ ext: String) -> [String] {
        lock.withLock { keys.filter { exists($0, ext) } }.sorted()
    }

    private func exists(_ dayKey: String, _ ext: String) -> Bool {
        FileManager.default.fileExists(atPath: url(dayKey, ext).path)
    }

    // MARK: - Puls

    /// Eigene Kopie des Pulses, weil der MetricsStore ihn nach 28 Tagen verwirft.
    /// Führt mit bereits gespeicherten Werten zusammen, neue Werte gewinnen.
    public func savePulse(_ samples: [HRSample], for dayKey: String) {
        guard !samples.isEmpty, lock.withLock({ keys.contains(dayKey) }) else { return }
        let old = read(dayKey, Self.pulseExtension)
        var merged: [Int: Double] = [:]
        for sample in (old.map(Self.parsePulse) ?? []) + samples
        where Self.isPlausible(sample.t) && sample.bpm > 0 && sample.bpm < 400 {
            merged[Int(sample.t.timeIntervalSince1970.rounded())] = sample.bpm
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(merged.count * 17)
        for (t, bpm) in merged.sorted(by: { $0.key < $1.key }) {
            Self.append(Double(t), decimals: 0, to: &bytes)
            bytes.append(Self.comma)
            Self.append(bpm, decimals: 1, to: &bytes)
            bytes.append(Self.newline)
        }
        let data = Data(bytes)
        guard !data.isEmpty, data != old else { return }
        lock.withLock {
            // Der Tag kann inzwischen gelöscht worden sein.
            guard keys.contains(dayKey) else { return }
            try? data.write(to: url(dayKey, Self.pulseExtension), options: Self.writingOptions)
        }
    }

    public func pulse(for dayKey: String) -> [HRSample] {
        read(dayKey, Self.pulseExtension).map(Self.parsePulse) ?? []
    }

    public func hasPulse(for dayKey: String) -> Bool {
        Self.isValid(dayKey) && FileManager.default.fileExists(atPath: url(dayKey, Self.pulseExtension).path)
    }

    /// Ändert sich, sobald Weg oder Pulskopie des Tages neu geschrieben wurden.
    /// Erspart es, unveränderte Tage für Monat und Jahr erneut auszuwerten.
    public func fingerprint(for dayKey: String) -> String {
        guard Self.isValid(dayKey) else { return "" }
        // Ohne Import unverändert, sonst lüde das Backup alte Wege erneut hoch.
        let track = exists(dayKey, Self.importExtension) ? [Self.importExtension, Self.trackExtension] : [Self.trackExtension]
        return (track + [Self.pulseExtension]).map { ext in
            let file = try? FileManager.default.attributesOfItem(atPath: url(dayKey, ext).path)
            let size = (file?[.size] as? NSNumber)?.intValue ?? 0
            let changed = (file?[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
            return "\(size)@\(changed)"
        }.enumerated().reduce("") { $0 + ($1.offset == 0 ? "" : $1.offset == track.count ? "|" : "+") + $1.element }
    }

    /// Wie `fingerprint`, aber nur für den Weg selbst.
    public func trackFingerprint(for dayKey: String) -> String {
        String(fingerprint(for: dayKey).prefix { $0 != "|" })
    }

    // MARK: - Löschen

    public func deleteDay(_ dayKey: String) {
        guard Self.isValid(dayKey) else { return }
        lock.withLock {
            for ext in [Self.trackExtension, Self.importExtension, Self.pulseExtension] {
                try? FileManager.default.removeItem(at: url(dayKey, ext))
            }
            if !exists(dayKey, Self.trackExtension), !exists(dayKey, Self.importExtension) { keys.remove(dayKey) }
        }
    }

    public func wipe() {
        lock.withLock {
            try? FileManager.default.removeItem(at: directory)
            createDirectory()
            keys = keys.filter { exists($0, Self.trackExtension) || exists($0, Self.importExtension) }
        }
    }

    // MARK: - Dateien

    /// Auch bei gesperrtem iPhone beschreibbar, sobald es nach dem Neustart
    /// einmal entsperrt wurde. Sonst risse die Aufzeichnung in der Tasche ab.
    private static var protection: [FileAttributeKey: Any]? {
        #if os(iOS)
        return [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        #else
        return nil
        #endif
    }

    private static var writingOptions: Data.WritingOptions {
        #if os(iOS)
        return [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        return [.atomic]
        #endif
    }

    private func createDirectory() {
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: Self.protection
        )
    }

    private func url(_ dayKey: String, _ ext: String) -> URL {
        directory.appendingPathComponent("\(dayKey).\(ext)")
    }

    private func read(_ dayKey: String, _ ext: String) -> Data? {
        guard Self.isValid(dayKey) else { return nil }
        return lock.withLock { try? Data(contentsOf: url(dayKey, ext)) }
    }

    private static func appendBytes(_ bytes: [UInt8], to url: URL) -> Bool {
        let manager = FileManager.default
        // createFile leert vorhandene Dateien, daher nur wenn wirklich keine da ist.
        if !manager.fileExists(atPath: url.path),
           !manager.createFile(atPath: url.path, contents: nil, attributes: protection) {
            return false
        }
        guard let handle = try? FileHandle(forUpdating: url) else { return false }
        defer { try? handle.close() }
        do {
            let end = try endOfLastLine(handle)
            do {
                try handle.write(contentsOf: Data(bytes))
                return true
            } catch {
                // Halb geschrieben (Speicher voll): zurück auf den alten Stand.
                try? handle.truncate(atOffset: end)
                return false
            }
        } catch {
            return false
        }
    }

    /// Setzt den Schreibzeiger hinter die letzte vollständige Zeile und schneidet
    /// einen abgerissenen Rest ab, damit er sich nicht mit der nächsten Zeile mischt.
    private static func endOfLastLine(_ handle: FileHandle) throws -> UInt64 {
        let size = try handle.seekToEnd()
        var end = size
        while end > 0 {
            let start = end > 256 ? end - 256 : 0
            // Meist genügt das letzte Byte.
            let from = end == size ? end - 1 : start
            try handle.seek(toOffset: from)
            let chunk = [UInt8](try handle.read(upToCount: Int(end - from)) ?? Data())
            if let index = chunk.lastIndex(of: newline) {
                end = from + UInt64(index) + 1
                break
            }
            end = from
        }
        if end < size { try handle.truncate(atOffset: end) }
        try handle.seek(toOffset: end)
        return end
    }

    // MARK: - Tageszuordnung

    private func dayKey(for point: TrackPoint) -> String? {
        guard Self.isPlausible(point.t), abs(point.lat) <= 90, abs(point.lon) <= 180, point.accuracy.isFinite else {
            return nil
        }
        // Wie gespeichert gerundet, damit Punkt und Datei am Tageswechsel zusammenpassen.
        let t = Date(timeIntervalSince1970: (point.t.timeIntervalSince1970 * 10).rounded() / 10)
        if let day = currentDay, t >= day.start, t < day.end { return day.key }
        let key = DayKey.string(from: t)
        if let start = DayKey.date(from: key), let end = DayKey.date(from: DayKey.addDays(key, 1)), start < end {
            currentDay = (key, start, end)
        }
        return key
    }

    private static func isValid(_ dayKey: String) -> Bool {
        dayKey.utf8.count == 10 && !dayKey.contains("/") && DayKey.date(from: dayKey) != nil
    }

    private static func isPlausible(_ date: Date) -> Bool {
        let t = date.timeIntervalSince1970
        return t > 0 && t < 32_503_680_000 // bis zum Jahr 3000
    }

    // MARK: - Format

    // Von Hand statt mit String(format:)/Double(String): unabhängig von der
    // Sprache und um ein Vielfaches schneller, wenn die Karte 30 Tage lädt.
    private static let comma = UInt8(ascii: ",")
    private static let newline = UInt8(ascii: "\n")
    private static let minus = UInt8(ascii: "-")
    private static let dot = UInt8(ascii: ".")
    private static let zero = UInt8(ascii: "0")
    private static let powers: [Double] = [1, 10, 100, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9]

    private static func encode(_ point: TrackPoint, into bytes: inout [UInt8]) {
        append(point.t.timeIntervalSince1970, decimals: 1, to: &bytes)
        bytes.append(comma)
        append(point.lat, decimals: 6, to: &bytes)
        bytes.append(comma)
        append(point.lon, decimals: 6, to: &bytes)
        bytes.append(comma)
        append(Stats.clamp(point.accuracy, -1, 99_999), decimals: 0, to: &bytes)
        bytes.append(comma)
        if let speed = point.speed, speed >= 0, speed < 10_000 {
            append(speed, decimals: 2, to: &bytes)
        }
        if let altitude = point.altitude, abs(altitude) < 20_000 {
            bytes.append(comma)
            append(altitude, decimals: 1, to: &bytes)
        }
        bytes.append(newline)
    }

    /// Dezimalzahl mit höchstens `decimals` Nachkommastellen, ohne Nullen am Ende.
    private static func append(_ value: Double, decimals: Int, to bytes: inout [UInt8]) {
        var scaled = Int((abs(value) * powers[decimals]).rounded())
        if value < 0, scaled > 0 { bytes.append(minus) }
        var places = decimals
        while places > 0, scaled % 10 == 0 {
            scaled /= 10
            places -= 1
        }
        var digits: [UInt8] = []
        repeat {
            digits.append(zero + UInt8(scaled % 10))
            scaled /= 10
            if places > 0, digits.count == places { digits.append(dot) }
        } while scaled > 0 || (places > 0 && digits.count <= places + 1)
        bytes.append(contentsOf: digits.reversed())
    }

    private static func parsePulse(_ data: Data) -> [HRSample] {
        var result: [HRSample] = []
        parseLines(data) { fields in
            guard fields.count == 2, let t = fields[0], let bpm = fields[1], bpm > 0 else { return }
            result.append(HRSample(t: Date(timeIntervalSince1970: t), bpm: bpm))
        }
        return result
    }

    /// Ruft `body` je vollständiger Zeile auf; leere Felder sind nil. Zeilen mit
    /// fremden Zeichen und ein Rest ohne Zeilenende werden übersprungen.
    private static func parseLines(_ data: Data, _ body: ([Double?]) -> Void) {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var fields: [Double?] = []
            var mantissa = 0, digits = 0, decimals = -1
            var negative = false, broken = false

            func finishField() {
                if digits == 0 {
                    if negative || decimals >= 0 { broken = true }
                    fields.append(nil)
                } else {
                    let value = Double(mantissa) / powers[max(0, decimals)]
                    fields.append(negative ? -value : value)
                }
                mantissa = 0
                digits = 0
                decimals = -1
                negative = false
            }

            for byte in raw {
                switch byte {
                case zero...(zero + 9):
                    digits += 1
                    if decimals >= 0 { decimals += 1 }
                    if digits > 17 || decimals > 9 {
                        broken = true
                        digits = 1
                        decimals = -1
                        mantissa = 0
                    } else {
                        mantissa = mantissa * 10 + Int(byte - zero)
                    }
                case dot:
                    if decimals >= 0 { broken = true }
                    decimals = 0
                case minus:
                    if digits > 0 || negative || decimals >= 0 { broken = true }
                    negative = true
                case comma:
                    finishField()
                case newline:
                    finishField()
                    if !broken { body(fields) }
                    fields.removeAll(keepingCapacity: true)
                    broken = false
                default:
                    broken = true
                }
            }
        }
    }
}
