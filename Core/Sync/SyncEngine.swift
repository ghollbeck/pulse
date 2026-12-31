import Foundation

public struct SyncProgress: Sendable {
    public let message: String
    public let fraction: Double

    public init(message: String, fraction: Double) {
        self.message = message
        self.fraction = fraction
    }
}

public struct SyncLogEntry: Codable, Sendable, Identifiable {
    public let id: UUID
    public let timestamp: Date
    public let metric: String
    public let detail: String
    public let isError: Bool

    public init(metric: String, detail: String, isError: Bool = false) {
        self.id = UUID()
        self.timestamp = Date()
        self.metric = metric
        self.detail = detail
        self.isError = isError
    }
}

public struct SyncOutcome: Sendable {
    public let updatedDays: [String: DayRecord]
    public let log: [SyncLogEntry]
    public let profile: UserProfile?
    public var hadErrors: Bool { log.contains { $0.isError } }

    public init(updatedDays: [String: DayRecord], log: [SyncLogEntry], profile: UserProfile?) {
        self.updatedDays = updatedDays
        self.log = log
        self.profile = profile
    }
}

public struct HistoryChunk: Sendable {
    public let days: [String: DayRecord]
    public let daysWithData: Int
    /// Netz oder Anmeldung: hier später weitermachen.
    public let failed: Bool
    public let log: [SyncLogEntry]
}

/// Orchestriert alle API-Abrufe für ein Zeitfenster. Jede Metrik wird isoliert
/// geladen — ein Fehler (z.B. ein noch nicht verfügbarer Datentyp) blockiert
/// die übrigen Metriken nicht, sondern landet nur im Sync-Log.
public final class SyncEngine: @unchecked Sendable {
    private let client: HealthAPIClient

    public init(client: HealthAPIClient) {
        self.client = client
    }

    /// Kompletter Sync in zwei Phasen: erst alle Tagesmetriken (schnell),
    /// dann die Intraday-Herzfrequenz (viele Requests, parallel + inkrementell).
    public func sync(
        existingDays: [String: DayRecord],
        daysBack: Int,
        hrDaysBack: Int,
        progress: (@Sendable (SyncProgress) -> Void)? = nil
    ) async -> SyncOutcome {
        let daily = await syncDailyMetrics(existingDays: existingDays, daysBack: daysBack) { p in
            progress?(SyncProgress(message: p.message, fraction: p.fraction * 0.55))
        }
        let hr = await syncIntradayHeartRate(existingDays: daily.updatedDays, hrDaysBack: hrDaysBack) { p in
            progress?(SyncProgress(message: p.message, fraction: 0.55 + p.fraction * 0.45))
        }
        return SyncOutcome(updatedDays: hr.updatedDays, log: daily.log + hr.log, profile: daily.profile)
    }

    /// Phase 1: alle Tagesmetriken (je 1–2 Requests). Nach dieser Phase sind
    /// Recovery, Schlaf und alle Tageswerte vollständig — nur die
    /// Intraday-HF (Strain-Detail) fehlt noch.
    public func syncDailyMetrics(
        existingDays: [String: DayRecord],
        daysBack: Int,
        endingAt endKey: String? = nil,
        progress: (@Sendable (SyncProgress) -> Void)? = nil
    ) async -> SyncOutcome {
        var days = existingDays
        var log: [SyncLogEntry] = []
        var profile: UserProfile?

        // Für den Verlauf endet das Fenster an einem früheren Tag.
        let todayKey = min(endKey ?? DayKey.today(), DayKey.today())
        let startKey = DayKey.addDays(todayKey, -(max(1, daysBack) - 1))
        guard let windowStart = DayKey.date(from: startKey) else {
            return SyncOutcome(updatedDays: days, log: [SyncLogEntry(metric: "Sync", detail: PulseLanguage.text("Ungültiges Zeitfenster", "Invalid time range"), isError: true)], profile: nil)
        }
        let windowEnd = min(Date(), DayKey.date(from: DayKey.addDays(todayKey, 1)) ?? Date())
        let syncStamp = Date()

        func note(_ metric: String, _ detail: String, error: Bool = false) {
            log.append(SyncLogEntry(metric: metric, detail: detail, isError: error))
        }

        func update(_ key: String, _ mutate: (inout DayRecord) -> Void) {
            guard key >= startKey, key <= todayKey else { return }
            var record = days[key] ?? DayRecord(date: key)
            mutate(&record)
            record.syncedAt = syncStamp
            days[key] = record
        }

        let totalSteps = 10.0
        var currentStep = 0.0
        func report(_ message: String) {
            progress?(SyncProgress(message: message, fraction: min(1, currentStep / totalSteps)))
            currentStep += 1
        }

        // 1. Profil
        report(PulseLanguage.text("Profil laden…", "Loading profile…"))
        do {
            profile = try await client.fetchProfile()
            note(Self.profileName, PulseLanguage.text("geladen", "loaded"))
        } catch {
            note(Self.profileName, Self.describe(error), error: true)
        }

        // 2. Schlaf-Sessions (Zuordnung zum Aufwach-Tag)
        report(PulseLanguage.text("Schlaf laden…", "Loading sleep…"))
        do {
            let sessions = try await client.fetchSleepSessions(
                start: windowStart.addingTimeInterval(-12 * 3600),
                end: windowEnd
            )
            var byDay: [String: [SleepSession]] = [:]
            for session in sessions {
                byDay[DayKey.string(from: session.end), default: []].append(session)
            }
            for (key, list) in byDay {
                var sorted = list.sorted { $0.start < $1.start }
                if !sorted.contains(where: { $0.isMainSleep }),
                   let longest = sorted.indices.max(by: { sorted[$0].minutesAsleep < sorted[$1].minutesAsleep }) {
                    sorted[longest].isMainSleep = true
                }
                update(key) { $0.sleepSessions = sorted }
            }
            note(PulseLanguage.text("Schlaf", "Sleep"), "\(sessions.count) Sessions")
        } catch {
            note(PulseLanguage.text("Schlaf", "Sleep"), Self.describe(error), error: true)
        }

        // 3. HRV (nächtlicher RMSSD). Fitbit liefert HRV je nach Gerät als
        // Sample-Strom ODER als Tagesaggregat — erst Samples, dann Tages-Fallback.
        report(PulseLanguage.text("HRV laden…", "Loading HRV…"))
        do {
            let result = try await client.fetchSamplesDetailed(
                type: "heart-rate-variability",
                payloadKey: "heartRateVariability",
                valueKeys: Self.hrvSampleKeys,
                start: windowStart.addingTimeInterval(-12 * 3600),
                end: windowEnd
            )
            let grouped = Self.hrvByNight(result.samples)
            for (key, samples) in grouped {
                update(key) {
                    $0.hrvSamples = samples
                    $0.hrvRmssd = Stats.mean(samples.map(\.rmssd))
                }
            }
            if grouped.isEmpty {
                // Wichtig für die Diagnose: kamen überhaupt Datenpunkte an?
                // rawCount > 0 heißt, Google liefert HRV, wir lesen nur das
                // Wertfeld falsch aus (dann gehören die Keys oben angepasst).
                if result.rawCount > 0 {
                    note("HRV", PulseLanguage.text("\(result.rawCount) Datenpunkte empfangen, aber kein Wert lesbar – Feldname prüfen", "\(result.rawCount) data points received, but none readable"), error: true)
                }
                do {
                    let daily = try await client.fetchDailyValues(
                        type: "daily-heart-rate-variability",
                        payloadKey: "dailyHeartRateVariability",
                        valueKeys: Self.hrvDailyKeys,
                        start: windowStart,
                        end: windowEnd
                    )
                    for (key, value) in daily {
                        update(key) { $0.hrvRmssd = value }
                    }
                    if daily.isEmpty {
                        note("HRV", PulseLanguage.text("keine Daten – weder Samples (\(result.rawCount) Rohpunkte) noch Tageswerte", "no data: neither samples (\(result.rawCount) raw points) nor daily values"), error: result.rawCount > 0)
                    } else {
                        note("HRV", PulseLanguage.text("\(daily.count) Tage (Tagesaggregat)", "\(daily.count) days (daily values)"))
                    }
                } catch {
                    note("HRV", PulseLanguage.text("keine Samples (\(result.rawCount) Rohpunkte); Tages-HRV: \(Self.describe(error))", "no samples (\(result.rawCount) raw points); daily HRV: \(Self.describe(error))"), error: true)
                }
            } else {
                note("HRV", PulseLanguage.text("\(result.samples.count) Samples, \(grouped.count) Nächte", "\(result.samples.count) samples, \(grouped.count) nights"))
            }
        } catch {
            note("HRV", Self.describe(error), error: true)
        }

        // 4. Atemfrequenz (Google-Health-Tagesaggregat aus dem Schlaf)
        report(PulseLanguage.text("Atemfrequenz laden…", "Loading respiration…"))
        do {
            let values = try await client.fetchDailyValues(
                type: "daily-respiratory-rate",
                payloadKey: "dailyRespiratoryRate",
                valueKeys: ["breathsPerMinute", "rate", "value"],
                start: windowStart,
                end: windowEnd
            )
            for (key, value) in values {
                update(key) { $0.respiratoryRate = value }
            }
            note(PulseLanguage.text("Atemfrequenz", "Respiration"), PulseLanguage.text("\(values.count) Tage", "\(values.count) days"))
        } catch {
            note(PulseLanguage.text("Atemfrequenz", "Respiration"), Self.describe(error), error: true)
        }

        // 5. SpO2 (nächtlicher Durchschnitt + Minimum)
        report(PulseLanguage.text("SpO₂ laden…", "Loading SpO₂…"))
        do {
            let samples = try await client.fetchSamples(
                type: "oxygen-saturation",
                payloadKey: "oxygenSaturation",
                valueKeys: ["percentage", "averagePercentage", "value"],
                start: windowStart.addingTimeInterval(-12 * 3600),
                end: windowEnd
            )
            var byNight: [String: [Double]] = [:]
            for sample in samples {
                byNight[DayKey.nightKey(for: sample.time), default: []].append(sample.value)
            }
            for (key, values) in byNight where !values.isEmpty {
                update(key) {
                    $0.spo2Avg = Stats.mean(values)
                    $0.spo2Min = values.min()
                }
            }
            note("SpO₂", PulseLanguage.text("\(byNight.count) Nächte", "\(byNight.count) nights"))
        } catch {
            note("SpO₂", Self.describe(error), error: true)
        }

        // 6. Temperatur (nächtliche Hauttemperatur-Ableitung, Tageswert)
        report(PulseLanguage.text("Temperatur laden…", "Loading temperature…"))
        do {
            let values = try await client.fetchDailyValues(
                type: "daily-sleep-temperature-derivations",
                payloadKey: "dailySleepTemperatureDerivations",
                valueKeys: ["nightlyTemperatureCelsius", "baselineTemperatureCelsius", "celsius", "value"],
                start: windowStart,
                end: windowEnd
            )
            for (key, value) in values {
                update(key) { $0.bodyTemp = value }
            }
            note(PulseLanguage.text("Temperatur", "Temperature"), PulseLanguage.text("\(values.count) Tage", "\(values.count) days"))
        } catch {
            note(PulseLanguage.text("Temperatur", "Temperature"), Self.describe(error), error: true)
        }

        // 7. Ruhepuls (Tagesdatentyp; Fallback später aus Nacht-HR)
        report(PulseLanguage.text("Ruhepuls laden…", "Loading resting heart rate…"))
        do {
            let values = try await client.fetchDailyValues(
                type: "daily-resting-heart-rate",
                payloadKey: "dailyRestingHeartRate",
                valueKeys: ["beatsPerMinute", "bpm", "value"],
                start: windowStart,
                end: windowEnd
            )
            for (key, value) in values {
                update(key) { $0.restingHR = value }
            }
            note(PulseLanguage.text("Ruhepuls", "Resting heart rate"), PulseLanguage.text("\(values.count) Tage", "\(values.count) days"))
        } catch {
            note(PulseLanguage.text("Ruhepuls", "Resting heart rate"), PulseLanguage.text("\(Self.describe(error)) – Fallback über Nacht-HF aktiv", "\(Self.describe(error)) – using overnight heart rate instead"), error: true)
        }

        // 7b. VO₂max / Cardio-Fitness (Tagesdatentyp, ml/kg/min)
        report(PulseLanguage.text("VO₂max laden…", "Loading VO₂max…"))
        do {
            let values = try await client.fetchDailyValues(
                type: "daily-vo2-max",
                payloadKey: "dailyVo2Max",
                valueKeys: ["vo2Max", "vo2max", "cardioFitnessScore", "value"],
                start: windowStart,
                end: windowEnd
            )
            for (key, value) in values {
                update(key) { $0.vo2max = value }
            }
            note("VO₂max", PulseLanguage.text("\(values.count) Tage", "\(values.count) days"))
        } catch {
            note("VO₂max", PulseLanguage.text("\(Self.describe(error)) – Fallback über HF-Ratio aktiv", "\(Self.describe(error)) – using the heart rate ratio instead"), error: true)
        }

        // 8. Schritte (Intervall-Samples → Tagessumme)
        report(PulseLanguage.text("Schritte laden…", "Loading steps…"))
        do {
            let samples = try await client.fetchSamples(
                type: "steps",
                payloadKey: "steps",
                valueKeys: ["count", "steps", "value"],
                start: windowStart,
                end: windowEnd,
                filterField: "interval.start_time"
            )
            var byDay: [String: Double] = [:]
            for sample in samples {
                byDay[DayKey.string(from: sample.time), default: 0] += sample.value
            }
            let timed = StepSample.buckets(samples)
            for (key, total) in byDay {
                update(key) {
                    $0.steps = Int(total)
                    $0.stepSamples = timed[key]
                }
            }
            note(PulseLanguage.text("Schritte", "Steps"), PulseLanguage.text("\(byDay.count) Tage", "\(byDay.count) days"))
        } catch {
            note(PulseLanguage.text("Schritte", "Steps"), Self.describe(error), error: true)
        }

        // 9. Workouts
        report(PulseLanguage.text("Workouts laden…", "Loading workouts…"))
        do {
            let workouts = try await client.fetchExerciseSessions(start: windowStart, end: windowEnd)
            var byDay: [String: [Workout]] = [:]
            for workout in workouts {
                byDay[DayKey.string(from: workout.start), default: []].append(workout)
            }
            for (key, list) in byDay {
                update(key) { $0.workouts = list.sorted { $0.start < $1.start } }
            }
            note("Workouts", "\(workouts.count) Sessions")
        } catch {
            note("Workouts", Self.describe(error), error: true)
        }

        progress?(SyncProgress(message: PulseLanguage.text("Fertig", "Done"), fraction: 1))
        return SyncOutcome(updatedDays: days, log: log, profile: profile)
    }

    // MARK: - Phase 2: Intraday-Herzfrequenz

    /// Ist die Intraday-HF dieses Tages erledigt (→ beim Sync überspringen)?
    /// - Heute und gestern werden IMMER neu geladen (die Uhr synct oft mit
    ///   Verzögerung in die Google-Health-App).
    /// - Ältere Tage gelten als erledigt, sobald sie einmal NACH ihrem Tagesende
    ///   geprüft wurden — **auch wenn der Tag leer blieb**. Sonst würden nie
    ///   getragene Vergangenheitstage bei jedem Sync erneut abgefragt.
    public static func isIntradayComplete(_ record: DayRecord?, dayKey: String) -> Bool {
        if dayKey >= DayKey.addDays(DayKey.today(), -1) { return false }
        guard let record, record.hrVersion == DayRecord.currentHRVersion, let hrSyncedAt = record.hrSyncedAt,
              let dayStart = DayKey.date(from: dayKey) else { return false }
        return hrSyncedAt >= dayStart.addingTimeInterval(24 * 3600)
    }

    /// Phase 2: lädt den Minutenpuls fehlender Tage, bis zu `maxConcurrent`
    /// Abschnitte von sechs Tagen parallel.
    public func syncIntradayHeartRate(
        existingDays: [String: DayRecord],
        hrDaysBack: Int,
        endingAt endKey: String? = nil,
        maxConcurrent: Int = 3,
        progress: (@Sendable (SyncProgress) -> Void)? = nil
    ) async -> SyncOutcome {
        var days = existingDays
        var log: [SyncLogEntry] = []
        let todayKey = min(endKey ?? DayKey.today(), DayKey.today())
        let startKey = DayKey.addDays(todayKey, -(max(1, hrDaysBack) - 1))
        let syncStamp = Date()

        let allKeys = DayKey.keys(from: startKey, to: todayKey)
        let keysToLoad = allKeys.filter { !Self.isIntradayComplete(days[$0], dayKey: $0) }
        let skipped = allKeys.count - keysToLoad.count

        guard !keysToLoad.isEmpty else {
            log.append(SyncLogEntry(metric: Self.heartRateName, detail: PulseLanguage.text("\(skipped) Tage bereits vollständig", "\(skipped) days already complete")))
            progress?(SyncProgress(message: PulseLanguage.text("Fertig", "Done"), fraction: 1))
            return SyncOutcome(updatedDays: days, log: log, profile: nil)
        }

        progress?(SyncProgress(message: PulseLanguage.text("Herzfrequenz laden… (0/\(keysToLoad.count) Tage)", "Loading heart rate… (0/\(keysToLoad.count) days)"), fraction: 0))

        let client = self.client
        var loaded = 0
        var failed = 0
        var done = 0
        var firstError: String?

        await withTaskGroup(of: [(String, Result<[HRSample], Error>)].self) { group in
            var iterator = Self.spans(keysToLoad).makeIterator()
            func next() {
                guard let span = iterator.next() else { return }
                // Uhr getragen, aber kein Puls im Rollup: dann die Einzelwerte fragen.
                let worn = Set(span.filter { key in
                    guard let day = days[key] else { return false }
                    return day.restingHR != nil || day.hrvSamples?.isEmpty == false || !day.workouts.isEmpty
                        || day.sleepSessions.contains { !$0.stages.isEmpty }
                })
                group.addTask { await Self.fetch(span, worn: worn, client: client, now: syncStamp) }
            }
            for _ in 0..<maxConcurrent { next() }
            for await results in group {
                for (key, result) in results {
                    switch result {
                    case .success(let samples):
                        done += 1
                        if samples.isEmpty, days[key] == nil { continue }
                        var record = days[key] ?? DayRecord(date: key)
                        // Eine dünnere Antwort ersetzt keinen volleren Tag.
                        if !samples.isEmpty, samples.count * 10 >= record.hrSamples.count * 9 {
                            record.hrSamples = samples
                            record.syncedAt = syncStamp
                            loaded += 1
                        }
                        // Auch leere Tage stempeln, damit sie nicht bei jedem Sync
                        // erneut abgefragt werden (heute/gestern laufen immer).
                        record.hrSyncedAt = syncStamp
                        record.hrVersion = DayRecord.currentHRVersion
                        days[key] = record
                    case .failure(let error):
                        done += 1
                        failed += 1
                        if firstError == nil { firstError = Self.describe(error) }
                    }
                }
                progress?(SyncProgress(
                    message: PulseLanguage.text("Herzfrequenz laden… (\(done)/\(keysToLoad.count) Tage)", "Loading heart rate… (\(done)/\(keysToLoad.count) days)"),
                    fraction: Double(done) / Double(keysToLoad.count)
                ))
                next()
            }
        }

        if loaded > 0 {
            let skipText = skipped > 0 ? PulseLanguage.text(", \(skipped) übersprungen", ", \(skipped) skipped") : ""
            log.append(SyncLogEntry(metric: Self.heartRateName, detail: PulseLanguage.text("\(loaded) Tage Intraday\(skipText)", "\(loaded) days by the minute\(skipText)")))
        } else if failed == 0 {
            log.append(SyncLogEntry(metric: Self.heartRateName, detail: skipped > 0 ? PulseLanguage.text("\(skipped) Tage bereits vollständig", "\(skipped) days already complete") : PulseLanguage.text("keine neuen Daten", "no new data")))
        }
        if failed > 0, let firstError {
            log.append(SyncLogEntry(metric: Self.heartRateName, detail: PulseLanguage.text("\(failed) Tag(e) fehlgeschlagen: \(firstError)", "\(failed) day(s) failed: \(firstError)"), isError: true))
        }

        // Ruhepuls-Fallback: 5. Perzentil der nächtlichen HF (00:00–08:00)
        for key in allKeys {
            guard var record = days[key], record.restingHR == nil, !record.hrSamples.isEmpty,
                  let dayStart = DayKey.date(from: key) else { continue }
            let nightEnd = dayStart.addingTimeInterval(8 * 3600)
            let nightSamples = record.hrSamples.filter { $0.t < nightEnd }.map { $0.bpm }
            let basis = nightSamples.count >= 30 ? nightSamples : record.hrSamples.map { $0.bpm }
            if let p5 = Stats.percentile(basis, 0.05) {
                record.restingHR = p5
                record.syncedAt = syncStamp
                days[key] = record
            }
        }

        progress?(SyncProgress(message: PulseLanguage.text("Fertig", "Done"), fraction: 1))
        return SyncOutcome(updatedDays: days, log: log, profile: nil)
    }

    /// Frühere Versionen haben Sportart, Puls und Strecke nicht gelesen. Holt
    /// sie für alle Tage nach, an denen noch etwas fehlt. `nil` bei einem Fehler,
    /// dann versucht es der nächste Sync wieder.
    public func workoutDetails(for days: [String: DayRecord]) async -> [String: [Workout]]? {
        var missing = days.filter { $0.value.workouts.contains { $0.type == nil } }.keys.sorted()[...]
        var found: [String: Workout] = [:]
        var keys: [String] = []
        while let first = missing.first {
            let end = DayKey.addDays(first, 90)
            let part = missing.prefix { $0 < end }
            keys += part
            missing = missing.dropFirst(part.count)
            guard let from = DayKey.date(from: first), let to = DayKey.date(from: end),
                  let list = try? await client.fetchExerciseSessions(start: from, end: to) else { return nil }
            for workout in list { found[workout.id] = workout }
        }
        // Was Google nicht mehr kennt, bleibt, wie es ist.
        return Dictionary(uniqueKeysWithValues: keys.map { key in (key, days[key]!.workouts.map { found[$0.id] ?? $0 }) })
    }

    /// Fasst aufeinanderfolgende Tage zu Anfragen zusammen, die neuesten zuerst.
    public static func spans(_ keys: [String], length: Int = HealthAPIClient.rollupDays) -> [[String]] {
        var result: [[String]] = []
        for key in keys.sorted() {
            if let last = result.last, last.count < length, DayKey.addDays(last[last.count - 1], 1) == key {
                result[result.count - 1].append(key)
            } else {
                result.append([key])
            }
        }
        return result.reversed()
    }

    private static func fetch(
        _ keys: [String], worn: Set<String>, client: HealthAPIClient, now: Date
    ) async -> [(String, Result<[HRSample], Error>)] {
        guard let first = keys.first, let last = keys.last, let start = DayKey.date(from: first),
              let after = DayKey.date(from: DayKey.addDays(last, 1)) else { return [] }
        var byDay: [String: [HRSample]]?
        // Ein Fehler hier ist nicht das Ende: Die Einzelwerte entscheiden.
        if let minutes = try? await client.fetchHeartRateMinutes(start: start, end: min(after, now)) {
            byDay = Dictionary(grouping: minutes) { DayKey.string(from: $0.t) }
        }
        var results: [(String, Result<[HRSample], Error>)] = []
        for key in keys {
            if let byDay {
                let samples = byDay[key] ?? []
                if !samples.isEmpty || !worn.contains(key) {
                    results.append((key, .success(removeSpikes(samples))))
                    continue
                }
            }
            guard let dayStart = DayKey.date(from: key), let next = DayKey.date(from: DayKey.addDays(key, 1)),
                  min(next, now) > dayStart else { continue }
            do {
                let samples = try await client.fetchSamples(
                    type: "heart-rate",
                    payloadKey: "heartRate",
                    valueKeys: ["beatsPerMinute", "bpm", "value"],
                    start: dayStart,
                    end: min(next, now)
                )
                results.append((key, .success(removeSpikes(downsampleToMinutes(samples)))))
            } catch {
                results.append((key, .failure(error)))
            }
        }
        return results
    }

    // MARK: - Ganzer Verlauf

    /// Ein Abschnitt des Verlaufs: `days` Tage bis `endKey`.
    public func syncHistory(
        existingDays: [String: DayRecord], endingAt endKey: String, days count: Int,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async -> HistoryChunk {
        let daily = await syncDailyMetrics(existingDays: existingDays, daysBack: count, endingAt: endKey) { progress?($0.fraction * 0.6) }
        let hr = await syncIntradayHeartRate(existingDays: daily.updatedDays, hrDaysBack: count, endingAt: endKey) { progress?(0.6 + $0.fraction * 0.4) }
        let startKey = DayKey.addDays(endKey, -(count - 1))
        let found = hr.updatedDays.values.filter { $0.date >= startKey && $0.date <= endKey && $0.hasMeasurements }.count
        // Profil und einzelne nicht unterstützte Typen dürfen scheitern.
        let errors = (daily.log + hr.log).filter { $0.isError && $0.metric != Self.profileName }
        let failed = errors.count >= 6 || errors.contains { $0.metric == Self.heartRateName }
        return HistoryChunk(days: hr.updatedDays, daysWithData: found, failed: failed, log: daily.log + hr.log)
    }

    // MARK: - Helfer

    /// Wertfelder laut Google-Health-Referenz (v4) zuerst, danach Fallbacks.
    public static let hrvSampleKeys = [
        "rootMeanSquareOfSuccessiveDifferencesMilliseconds",
        "rmssd", "rmssdMilliseconds", "milliseconds", "dailyRmssd", "value",
    ]
    public static let hrvDailyKeys = [
        "averageHeartRateVariabilityMilliseconds",
        "rmssdMilliseconds", "rmssd", "milliseconds", "value",
    ]

    /// HRV-Messfenster je Aufwach-Tag, chronologisch und ohne Verdichtung.
    /// Fenster ohne gültigen Wert (0, negativ, nicht endlich) werden übersprungen.
    public static func hrvByNight(_ samples: [SamplePoint]) -> [String: [HRVSample]] {
        var result: [String: [HRVSample]] = [:]
        for sample in samples.sorted(by: { $0.time < $1.time })
        where sample.value.isFinite && sample.value > 0 {
            result[DayKey.nightKey(for: sample.time), default: []]
                .append(HRVSample(t: sample.time, rmssd: sample.value))
        }
        return result
    }

    /// Gruppiert Samples nach Aufwach-Tag (Nacht-Zuordnung via +6h-Verschiebung).
    public static func groupByNight(_ samples: [SamplePoint]) -> [String: [Double]] {
        var result: [String: [Double]] = [:]
        for sample in samples {
            result[DayKey.nightKey(for: sample.time), default: []].append(sample.value)
        }
        return result
    }

    /// Glättet isolierte Herzfrequenz-Artefakte: Ein einzelnes Sample, das
    /// gegenüber **beiden** Nachbarn um mehr als `maxJump` in dieselbe Richtung
    /// ausschlägt (physiologisch unmöglich in 1 Minute), wird durch den
    /// Nachbar-Mittelwert ersetzt. Echte Anstiege sind graduell und bleiben.
    public static func removeSpikes(_ samples: [HRSample], maxJump: Double = 40) -> [HRSample] {
        guard samples.count >= 3 else { return samples }
        var result = samples
        for i in 1..<(samples.count - 1) {
            let prev = samples[i - 1].bpm
            let cur = samples[i].bpm
            let next = samples[i + 1].bpm
            let dPrev = cur - prev
            let dNext = cur - next
            // Beide Differenzen groß und gleiches Vorzeichen → isolierte Spitze/Delle.
            if abs(dPrev) > maxJump, abs(dNext) > maxJump, dPrev * dNext > 0 {
                result[i] = HRSample(t: samples[i].t, bpm: (prev + next) / 2)
            }
        }
        return result
    }

    /// Reduziert Roh-Samples (bis zu 5-Sekunden-Auflösung) auf Minuten-Mittelwerte.
    public static func downsampleToMinutes(_ samples: [SamplePoint]) -> [HRSample] {
        var buckets: [Date: (sum: Double, count: Int)] = [:]
        for sample in samples {
            let bucket = Date(timeIntervalSince1970: (sample.time.timeIntervalSince1970 / 60).rounded(.down) * 60)
            let existing = buckets[bucket] ?? (0, 0)
            buckets[bucket] = (existing.sum + sample.value, existing.count + 1)
        }
        return buckets
            .map { HRSample(t: $0.key, bpm: $0.value.sum / Double($0.value.count)) }
            .sorted { $0.t < $1.t }
    }

    private static var profileName: String { PulseLanguage.text("Profil", "Profile") }
    private static var heartRateName: String { PulseLanguage.text("Herzfrequenz", "Heart rate") }

    static func describe(_ error: Error) -> String {
        if let apiError = error as? APIError {
            return apiError.localizedDescription
        }
        if let authError = error as? AuthError {
            return authError.localizedDescription
        }
        return error.localizedDescription
    }
}
