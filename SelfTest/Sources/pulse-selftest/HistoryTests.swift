import Foundation
import PulseCore

func runHistoryTests() {
    section("Verlauf: Messreihen dauerhaft speichern")
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let oldKey = DayKey.addDays(DayKey.today(), -800)
    let start = DayKey.date(from: oldKey)!
    var record = DayRecord(date: oldKey)
    record.restingHR = 55
    record.hrSamples = (0..<1440).map { HRSample(t: start.addingTimeInterval(Double($0) * 60), bpm: 60.4 + Double($0 % 9)) }
    record.hrvSamples = [HRVSample(t: start.addingTimeInterval(-3600), rmssd: 83.6)]
    record.stepSamples = []
    var bare = DayRecord(date: DayKey.addDays(oldKey, 1))
    bare.steps = 4000

    // Datei einer älteren App-Version: alles in days.json.
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try? encoder.encode([oldKey: record, bare.date: bare]).write(to: folder.appendingPathComponent("days.json"))
    let store = MetricsStore(directory: folder)
    check(store.days[oldKey]?.hrSamples.count == 1440, "Alte days.json wird übernommen")
    let before = (try? Data(contentsOf: store.fileURL).count) ?? 0
    check(store.save(), "Speichern")
    let after = (try? Data(contentsOf: store.fileURL).count) ?? .max
    check(after * 50 < before, "days.json schrumpft (\(before) → \(after) Bytes)")
    let again = MetricsStore(directory: folder)
    let restored = again.days[oldKey]?.hrSamples ?? []
    check(restored.count == 1440 && zip(restored, record.hrSamples).allSatisfy { $0.t == $1.t && abs($0.bpm - $1.bpm) < 0.001 },
          "800 Tage alter Minutenpuls bleibt erhalten")
    check(again.days[oldKey]?.hrvSamples == record.hrvSamples && again.days[oldKey]?.stepSamples == [], "HRV vor Mitternacht und leere Schrittliste")
    check(again.days[bare.date]?.stepSamples == nil && again.days[bare.date]?.steps == 4000, "Tag ohne Reihen")
    let file = folder.appendingPathComponent("samples/\(oldKey).bin")
    try? Data([1, 2, 3]).write(to: file)
    check(MetricsStore(directory: folder).days[oldKey]?.restingHR == 55, "Beschädigte Datei stürzt nicht ab")
    again.wipe()
    check(!FileManager.default.fileExists(atPath: file.path), "Löschen entfernt auch die Messreihen")

    section("Verlauf: Abfragen bei Google")
    let keysOfTenDays = (0..<10).map { DayKey.addDays("2026-03-01", $0) }
    check(SyncEngine.spans(keysOfTenDays + ["2026-05-01"]).map(\.count) == [1, 4, 6], "Sechs Tage je Anfrage, neueste zuerst")
    var stamped = record
    stamped.hrSyncedAt = Date()
    check(!SyncEngine.isIntradayComplete(stamped, dayKey: oldKey), "Mit dem alten Fehler geladene Tage werden erneuert")
    let minute = HealthAPIClient.parseHeartRateMinute([
        "startTime": "2026-12-16T08:42:00Z", "endTime": "2026-12-16T08:43:00Z",
        "heartRate": ["beatsPerMinuteAvg": 71.5, "beatsPerMinuteMax": 90, "beatsPerMinuteMin": 60],
    ])
    check(minute?.bpm == 71.5, "Minutenmittel, nicht Maximum")
    check(HealthAPIClient.parseHeartRateMinute(["startTime": "2026-12-16T08:42:00Z", "heartRate": ["beatsPerMinuteMax": 90]]) == nil,
          "Unbekannte Felder werden nicht geraten")

    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [HistoryStub.self]
    let session = URLSession(configuration: configuration)
    let auth = GoogleAuth(session: session, usesKeychain: false)
    let config = GoogleOAuthConfig(clientID: "1-a.apps.googleusercontent.com")
    HistoryStub.reset()
    _ = historyWait { try? await auth.exchange(code: "c", pkce: PKCE(), config: config) }
    let engine = SyncEngine(client: HealthAPIClient(auth: auth, config: config, session: session))
    let worn = DayKey.addDays(DayKey.today(), -12)

    HistoryStub.rollup = .values
    var outcome = historyWait { await engine.syncHistory(existingDays: [:], endingAt: worn, days: 3) }
    let loaded = outcome.days[worn]?.hrSamples.count ?? 0
    check(loaded == 1440 && !outcome.failed, "Minutenpuls eines 12 Tage alten Tages (\(loaded))")
    check(HistoryStub.filters.allSatisfy { !$0.contains("<=") } && HistoryStub.filters.contains { $0.contains(" < ") }, "Nie <=, das lehnt Google ab")
    check(!HistoryStub.paths.contains { $0.contains("/heart-rate/dataPoints") && !$0.contains("rollUp") }, "Keine Sekundenwerte nötig")
    check(outcome.days.keys.allSatisfy { $0 <= worn }, "Der Abschnitt endet am gewünschten Tag")

    HistoryStub.reset()
    HistoryStub.rollup = .unreadable
    outcome = historyWait { await engine.syncHistory(existingDays: [:], endingAt: worn, days: 1) }
    check(outcome.days[worn]?.hrSamples.first?.bpm == 64, "Unlesbarer Rollup: Einzelwerte springen ein")

    HistoryStub.reset()
    HistoryStub.rollup = .empty
    outcome = historyWait { await engine.syncHistory(existingDays: [:], endingAt: "2015-05-05", days: 5) }
    check(outcome.daysWithData == 0 && outcome.days.isEmpty && !outcome.failed, "Leerer Zeitraum legt keine Tage an")

    HistoryStub.reset()
    HistoryStub.offline = true
    let existing = [oldKey: record]
    outcome = historyWait { await engine.syncHistory(existingDays: existing, endingAt: oldKey, days: 2) }
    check(outcome.failed && outcome.days[oldKey]?.hrSamples.count == 1440, "Offline: Abschnitt bleibt offen, Vorhandenes bleibt")

    timing(folder)
}

private func timing(_ folder: URL) {
    section("Verlauf: Tempo mit vielen Jahren")
    var many: [String: DayRecord] = [:]
    let today = DayKey.today()
    for offset in 0..<1825 {
        let key = DayKey.addDays(today, -offset)
        var item = DayRecord(date: key)
        let midnight = DayKey.date(from: key)!
        item.steps = 7000
        item.restingHR = 54
        item.hrvRmssd = 60 + Double(offset % 17)
        if offset < 730 {
            item.hrSamples = (0..<1440).map {
                HRSample(t: midnight.addingTimeInterval(Double($0) * 60), bpm: 58 + Double(($0 / 7 + offset) % 60))
            }
            item.sleepSessions = [SleepSession(id: key, start: midnight, end: midnight.addingTimeInterval(7 * 3600), minutesAsleep: 400, minutesAwake: 20)]
        }
        many[key] = item
    }
    let keys = many.keys.sorted()
    let clock = ContinuousClock()
    var strain: [String: StrainResult] = [:]
    let strainTime = clock.measure {
        for (key, item) in many { strain[key] = StrainEngine.dayStrain(record: item, restingHR: 54) }
    }
    var sleep: [String: SleepAnalysis] = [:]
    let sleepTime = clock.measure { sleep = SleepEngine.analyze(days: many, strainByDay: strain.mapValues(\.strain)) }
    let recoveryTime = clock.measure {
        var history: [DayRecord] = []
        for key in keys {
            _ = RecoveryEngine.compute(dateKey: key, today: many[key]!, history: history, sleepPerformance: 80)
            history.append(many[key]!)
        }
    }
    let vitalsTime = clock.measure {
        _ = VitalsEngine.compute(VitalsInputs(
            days: many, sleep: sleep, strain: strain, recovery: [:], ages: [:], maxHR: 190, age: 30, sex: .male
        ))
    }
    var histogram = PulseHistogram([:])
    let histogramTime = clock.measure { histogram = PulseHistogram(many) }
    let maximum = histogram.maximum(for: keys.suffix(30).compactMap { many[$0] }) ?? 0
    check(maximum >= 114 && maximum <= 117, "97,5. Perzentil aus der Verteilung (\(maximum))")
    let store = MetricsStore(directory: folder)
    store.replaceAll(many)
    let saveTime = clock.measure { store.save() }
    let loadTime = clock.measure { _ = MetricsStore(directory: folder) }
    print("    5 Jahre, davon 2 mit Minutenpuls: Strain \(strainTime), Schlaf \(sleepTime), Recovery \(recoveryTime), "
        + "Vital \(vitalsTime), Verteilung \(histogramTime), Speichern \(saveTime), Laden \(loadTime)")
}

private final class HistoryBox<T>: @unchecked Sendable { var value: T? }

private func historyWait<T>(_ work: @escaping @Sendable () async -> T) -> T {
    let box = HistoryBox<T>()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        box.value = await work()
        done.signal()
    }
    done.wait()
    return box.value!
}

/// Spielt die Google Health API nach, samt ihrer Ablehnung von `<=`.
final class HistoryStub: URLProtocol {
    enum Rollup { case values, unreadable, empty }
    nonisolated(unsafe) static var rollup = Rollup.values
    nonisolated(unsafe) static var offline = false
    nonisolated(unsafe) static var filters: [String] = []
    nonisolated(unsafe) static var paths: [String] = []
    private static let lock = NSLock()

    static func reset() {
        lock.withLock {
            rollup = .values
            offline = false
            filters = []
            paths = []
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        if Self.offline {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let filter = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "filter" }?.value ?? ""
        Self.lock.withLock {
            Self.paths.append(url.path)
            if !filter.isEmpty { Self.filters.append(filter) }
        }
        var status = 200
        var body: [String: Any] = [:]
        if url.host == "oauth2.googleapis.com" {
            body = ["access_token": "t", "refresh_token": "r", "expires_in": 3600]
        } else if filter.contains("<=") {
            status = 400
        } else if url.path.contains("rollUp") {
            body = ["rollupDataPoints": Self.rollup == .empty ? [] : Self.minutes(request)]
        } else if url.path.contains("/heart-rate/dataPoints"), Self.rollup != .empty,
                  let time = filter.components(separatedBy: "\"").dropFirst().first {
            body = ["dataPoints": [["heartRate": ["sampleTime": ["physicalTime": time], "beatsPerMinute": "64"]]]]
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: body))
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func minutes(_ request: URLRequest) -> [[String: Any]] {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer[0..<count])
            }
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let range = json?["range"] as? [String: String] ?? [:]
        let formatter = ISO8601DateFormatter()
        guard let start = formatter.date(from: range["startTime"] ?? ""),
              let end = formatter.date(from: range["endTime"] ?? "") else { return [] }
        return stride(from: 0, to: end.timeIntervalSince(start), by: 60).map { offset in
            [
                "startTime": formatter.string(from: start.addingTimeInterval(offset)),
                "heartRate": rollup == .unreadable ? ["mystery": 1] : ["beatsPerMinuteAvg": 70.5],
            ]
        }
    }
}
