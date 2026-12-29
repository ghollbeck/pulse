import Foundation

/// Verbindet die aufgezeichneten Wege mit dem Puls aus dem MetricsStore.
extension AppModel {
    private var tracks: TrackStore { LocationTracker.shared.store }

    /// Alle Tage mit Weg im Zeitraum, chronologisch, dazu die Tageswerte für die Karte.
    func loadTracks(in range: ClosedRange<String>, isOverview: Bool) async -> TrackLoad {
        LocationTracker.shared.saveBuffer() // auch die letzten Sekunden zeigen
        let tracks = self.tracks
        let recorded = Set(tracks.dayKeys.filter(range.contains))
        let keys = demoMode ? recorded.union(store.days.keys.filter(range.contains)) : recorded

        var context = TrackContext(maxHR: strainConfig.maxHR)
        let inputs = keys.sorted().map { key -> TrackLoader.Input in
            // Echte Wege nie mit erfundenen Demo-Werten einfärben.
            if demoMode, recorded.contains(key) { return .init(key: key, synced: [], demo: nil) }
            let record = store.days[key]
            context.restingHR[key] = record?.restingHR
            context.recovery[key] = recoveryResults[key].map { Double($0.score) }
            context.sleep[key] = sleepAnalyses[key].flatMap { $0.hasData ? $0.performance : nil }
            if let day = vitals[key] {
                context.readiness[key] = day.readiness.map { Double($0.score) }
                context.sleepScore[key] = day.sleepScore.map { Double($0.score) }
                if !day.curve.isEmpty {
                    context.stress[key] = TrackCurve(day.curve.compactMap { point in point.stress.map { (t: point.t, value: $0) } })
                    context.bodyBattery[key] = TrackCurve(day.curve.map { (t: $0.t, value: $0.battery) })
                }
            }
            return .init(key: key, synced: record?.hrSamples ?? [], demo: demoMode ? record : nil)
        }
        return TrackLoad(
            days: await TrackLoader.load(inputs, from: tracks, isOverview: isOverview),
            context: context
        )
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
