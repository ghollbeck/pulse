import Foundation

/// Ausgewerteter Tag samt dem, was die Übersicht vom Puls braucht.
struct TrackDayResult: Sendable {
    var day: TrackDay
    /// Minutenpuls während der Aufzeichnung; im Überblick leer, dort genügt die Summe.
    var heartRate: [HRSample]
    var pulseSum: Double
    var pulseCount: Int
}

struct TrackLoad: Sendable {
    var days: [TrackDayResult]
    var context: TrackContext
}

/// Lädt und wertet Tage abseits des Main Threads aus. Ein Jahr hat Hunderte
/// Dateien: mehrere gleichzeitig, und nur, was sich seit dem letzten Mal geändert hat.
enum TrackLoader {
    struct Input: Sendable {
        var key: String
        /// Minutenpuls aus dem MetricsStore, falls noch vorhanden.
        var synced: [HRSample]
        /// Gesetzt, wenn der Weg für den Demo-Modus erfunden wird.
        var demo: DayRecord?
    }

    /// Bricht mit der umgebenden Task ab; das Ergebnis ist dann unvollständig.
    static func load(_ inputs: [Input], from tracks: TrackStore, isOverview: Bool) async -> [TrackDayResult] {
        await withTaskGroup(of: (Int, TrackDayResult?).self) { group in
            var results = [TrackDayResult?](repeating: nil, count: inputs.count)
            var next = 0
            func addNext() {
                guard next < inputs.count, !Task.isCancelled else { return }
                let index = next
                next += 1
                group.addTask {
                    guard !Task.isCancelled else { return (index, nil) }
                    return (index, result(for: inputs[index], from: tracks, isOverview: isOverview))
                }
            }
            for _ in 0..<max(2, min(6, ProcessInfo.processInfo.activeProcessorCount)) { addNext() }
            for await (index, result) in group {
                results[index] = result
                addNext()
            }
            return results.compactMap { $0 }
        }
    }

    private static func result(for input: Input, from tracks: TrackStore, isOverview: Bool) -> TrackDayResult? {
        let last = input.synced.last
        let pulseMark = "\(input.synced.count)/\(last?.t.timeIntervalSince1970 ?? 0)/\(last?.bpm ?? 0)"
        let source = input.demo.map { "demo/\($0.restingHR ?? 0)" } ?? tracks.fingerprint(for: input.key)
        let signature = "\(source)/\(pulseMark)"
        // Der heutige Demo-Weg wächst mit der Uhr.
        let isCacheable = input.demo == nil || input.key != DayKey.today()
        let cache = isOverview ? overviewCache : dayCache
        if isCacheable, let cached = cache.value(for: input.key, signature: signature) { return cached }

        let points: [TrackPoint]
        let pulse: [HRSample]
        var imported: [ImportedSegment] = []
        if let demo = input.demo {
            points = DemoTracks.points(for: demo)
            pulse = DemoTracks.pulse(for: demo, points: points)
        } else {
            points = tracks.points(for: input.key)
            imported = tracks.imported(for: input.key)
            pulse = input.synced.isEmpty ? tracks.pulse(for: input.key) : input.synced
        }
        guard !points.isEmpty || !imported.isEmpty else { return nil }
        let day = TrackAnalyzer.analyze(
            dayKey: input.key, points: points, heartRate: pulse, imported: imported, detail: isOverview ? .coarse : .fine
        )
        let located = TrackScene.located(pulse, in: [day])
        let result = TrackDayResult(
            day: day, heartRate: isOverview ? [] : located,
            pulseSum: located.reduce(0) { $0 + $1.bpm }, pulseCount: located.count
        )
        if isCacheable { cache.store(result, for: input.key, signature: signature) }
        return result
    }

    // MARK: - Zwischenspeicher

    // Einzelne Tage sind fein aufgelöst und groß, davon genügen wenige.
    private static let dayCache = Cache(limit: 14)
    /// Gut zwei Jahre.
    private static let overviewCache = Cache(limit: 800)

    static func clearCache() {
        dayCache.clear()
        overviewCache.clear()
    }

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: (signature: String, result: TrackDayResult)] = [:]
        private let limit: Int

        init(limit: Int) { self.limit = limit }

        func value(for key: String, signature: String) -> TrackDayResult? {
            lock.withLock { entries[key].flatMap { $0.signature == signature ? $0.result : nil } }
        }

        func store(_ result: TrackDayResult, for key: String, signature: String) {
            lock.withLock {
                if entries.count >= limit, entries[key] == nil { entries.removeAll() }
                entries[key] = (signature, result)
            }
        }

        func clear() { lock.withLock { entries.removeAll() } }
    }
}
