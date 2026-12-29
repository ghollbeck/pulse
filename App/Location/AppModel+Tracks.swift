import Foundation

/// Verbindet die aufgezeichneten Wege mit dem Puls aus dem MetricsStore.
extension AppModel {
    private var tracks: TrackStore { LocationTracker.shared.store }

    /// Ausgewertete Tage in der Reihenfolge der Keys; Tage ohne Weg fehlen.
    func trackDays(for keys: [String]) async -> [TrackDay] {
        LocationTracker.shared.saveBuffer() // auch die letzten Sekunden zeigen
        let tracks = self.tracks
        let records = keys.reduce(into: [String: DayRecord]()) { $0[$1] = store.days[$1] }
        let demo = demoMode

        return await Task.detached(priority: .userInitiated) {
            keys.compactMap { key -> TrackDay? in
                let record = records[key]
                let points = tracks.points(for: key)
                if !points.isEmpty {
                    // Echte Wege nie mit erfundenem Demo-Puls einfärben.
                    let synced = demo ? [] : (record?.hrSamples ?? [])
                    let pulse = synced.isEmpty ? tracks.pulse(for: key) : synced
                    return TrackAnalyzer.analyze(dayKey: key, points: points, heartRate: pulse)
                }
                guard demo, let record else { return nil }
                let demoPoints = DemoTracks.points(for: record)
                guard !demoPoints.isEmpty else { return nil }
                return TrackAnalyzer.analyze(dayKey: key, points: demoPoints, heartRate: record.hrSamples)
            }
        }.value
    }

    func hasTrack(on key: String) -> Bool {
        _ = LocationTracker.shared.revision // TrackStore selbst ist nicht beobachtbar
        return (demoMode && store.days[key] != nil) || tracks.dayKeys.contains(key)
    }

    /// Erster Tag mit Weg bis heute; nil ohne Wege.
    var trackRange: ClosedRange<String>? {
        _ = LocationTracker.shared.revision
        let first = [tracks.dayKeys.first, demoMode ? store.sortedKeys.first : nil].compactMap { $0 }.min()
        guard let first else { return nil }
        return first...max(first, DayKey.today())
    }

    /// Sichert den Minutenpuls für Tage mit Weg, bevor der MetricsStore ihn nach
    /// 28 Tagen verwirft. Vor `store.save()` aufrufen: der Stand wird hier kopiert,
    /// geschrieben wird abseits des Main Threads.
    func keepPulseForTracks() {
        guard !demoMode else { return }
        var pending: [(key: String, samples: [HRSample])] = []
        for key in tracks.dayKeys {
            guard let samples = store.days[key]?.hrSamples, !samples.isEmpty,
                  savedPulse[key] != samples || !tracks.hasPulse(for: key) else { continue }
            savedPulse[key] = samples
            pending.append((key, samples))
        }
        guard !pending.isEmpty else { return }
        let tracks = self.tracks
        let batch = pending
        let previous = pulseSaving
        pulseSaving = Task.detached(priority: .utility) {
            await previous?.value // Reihenfolge wahren, der neuere Stand gewinnt
            for (key, samples) in batch {
                tracks.savePulse(samples, for: key)
            }
        }
    }
}
