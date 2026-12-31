import Foundation

public struct SamplePoint: Sendable {
    public let time: Date
    public let value: Double
    /// Ende des Messintervalls, z. B. bei Schritten.
    public let end: Date?

    public init(time: Date, value: Double, end: Date? = nil) {
        self.time = time
        self.value = value
        self.end = end
    }
}

public enum APIError: Error, LocalizedError, Sendable {
    case http(Int, String)
    case badResponse(String)
    case allVariantsFailed(String)

    public var errorDescription: String? {
        switch self {
        case .http(let code, let body):
            return "HTTP \(code): \(body)"
        case .badResponse(let message):
            return PulseLanguage.text("Unerwartete Antwort: \(message)", "Unexpected answer: \(message)")
        case .allVariantsFailed(let message):
            return PulseLanguage.text("Google hat die Daten nicht geliefert: \(message)", "Google did not deliver the data: \(message)")
        }
    }
}

/// Client für die Google Health API (v4).
/// Basis: https://health.googleapis.com/v4 — Datentypen als kebab-case in der URL,
/// Filter nach AIP-160 (snake_case-Feldpfade). Da die API neu ist, probiert der
/// Client je Datentyp mehrere Lesevarianten (reconcile → list → list nur mit
/// Startfilter) und merkt sich die funktionierende.
public final class HealthAPIClient: @unchecked Sendable {
    public static let baseURL = URL(string: "https://health.googleapis.com/v4")!

    private let auth: GoogleAuth
    private let config: GoogleOAuthConfig
    private let session: URLSession
    private let lock = NSLock()
    private var workingVariant: [String: ReadVariant] = [:]

    // Globale Drossel: Google erlaubt 300 Requests/min pro Nutzer (~5/s).
    // Alle Requests – auch parallele – halten einen Mindestabstand ein; ein
    // 429 verschiebt das Zeitfenster für ALLE Tasks nach hinten (Cooldown).
    private var nextAllowedRequest = Date.distantPast
    private let minRequestInterval: TimeInterval = 0.25

    public init(auth: GoogleAuth, config: GoogleOAuthConfig, session: URLSession = .shared) {
        self.auth = auth
        self.config = config
        self.session = session
    }

    enum ReadVariant: CaseIterable {
        case listRange
        /// Alles ab Start, neueste zuerst: nur wenn der Datentyp kein Ende erlaubt.
        case listFrom
        case reconcileRange
    }

    /// Zeitformat des Filterwerts — je Datentyp unterschiedlich.
    public enum TimeFilterFormat {
        case physical      // RFC-3339 mit Z (Sample-/Session-Zeiten, z.B. Schlaf)
        case civilDate     // "yyyy-MM-dd" (Tagesdatentypen, `date`)
        case civilDateTime // lokale Zivilzeit ohne Z (z.B. exercise.interval.civil_start_time)
    }

    private static let filterFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let civilDateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f
    }()

    // MARK: - Roh-Datenpunkte

    /// Lädt alle Datenpunkte eines Typs im Zeitfenster (mit Pagination).
    /// - Parameters:
    ///   - type: kebab-case-Datentyp der URL, z.B. "heart-rate"
    ///   - payloadKey: camelCase-Key des Payloads im Datenpunkt, z.B. "heartRate"
    ///   - filterField: Feldpfad hinter dem Payload-Key, z.B. "sample_time.physical_time"
    ///   - timeFormat: Zeitformat des Filterwerts (physisch / Zivildatum / Zivilzeit)
    public func fetchRawDataPoints(
        type: String,
        payloadKey: String,
        filterField: String,
        start: Date,
        end: Date,
        timeFormat: TimeFilterFormat = .physical
    ) async throws -> [[String: Any]] {
        let fieldPath = "\(JSONExtract.snakeCase(payloadKey)).\(filterField)"
        let startValue: String
        let endValue: String
        switch timeFormat {
        case .physical:
            startValue = Self.filterFormatter.string(from: start)
            endValue = Self.filterFormatter.string(from: end)
        case .civilDate:
            startValue = DayKey.string(from: start)
            endValue = DayKey.addDays(DayKey.string(from: end), 1) // Ende ist ausschließlich
        case .civilDateTime:
            startValue = Self.civilDateTimeFormatter.string(from: start)
            endValue = Self.civilDateTimeFormatter.string(from: end)
        }
        // Die API kennt nur >= und <. Mit <= antwortet sie mit 400.
        let rangeFilter = "\(fieldPath) >= \"\(startValue)\" AND \(fieldPath) < \"\(endValue)\""
        let fromFilter = "\(fieldPath) >= \"\(startValue)\""

        let variants: [ReadVariant]
        if let known = knownVariant(for: type) {
            variants = [known]
        } else {
            variants = ReadVariant.allCases
        }

        var lastError: Error?
        for variant in variants {
            let filter = variant == .listFrom ? fromFilter : rangeFilter
            let reconcile = variant == .reconcileRange
            do {
                let points = try await fetchPaginated(type: type, filter: filter, reconcile: reconcile)
                setKnownVariant(variant, for: type)
                return points
            } catch let error as APIError {
                if case .http(let code, _) = error, code == 400 || code == 404 {
                    lastError = error
                    continue
                }
                throw error
            }
        }
        throw APIError.allVariantsFailed(lastError.map { "\($0.localizedDescription)" } ?? PulseLanguage.text("unbekannt", "unknown"))
    }

    private static let maximumPages = 60

    // MARK: - Minutenpuls als Rollup

    /// Längster Zeitraum je Anfrage: 6 Tage × 1440 Minuten passen auf eine Seite.
    public static let rollupDays = 6

    /// Mittlerer Puls je Minute, von Google gerechnet: eine Anfrage statt rund
    /// neun Seiten Sekundenwerten je Tag. nil, wenn die Antwort nicht lesbar ist;
    /// dann gelten die Einzelwerte.
    public func fetchHeartRateMinutes(start: Date, end: Date) async throws -> [HRSample]? {
        var samples: [HRSample] = []
        var pageToken: String?
        var received = 0
        var pages = 0
        repeat {
            var body: [String: Any] = [
                "range": [
                    "startTime": Self.filterFormatter.string(from: start),
                    "endTime": Self.filterFormatter.string(from: end),
                ],
                "windowSize": "60s",
                "pageSize": 10_000,
            ]
            if let pageToken { body["pageToken"] = pageToken }
            let json = try await getJSON(path: "/users/me/dataTypes/heart-rate/dataPoints:rollUp", query: [], body: body)
            let points = (json["rollupDataPoints"] as? [[String: Any]]) ?? []
            received += points.count
            samples += points.compactMap(Self.parseHeartRateMinute)
            pageToken = (json["nextPageToken"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            pages += 1
        } while pageToken != nil && pages < Self.maximumPages
        guard pageToken == nil, received == 0 || !samples.isEmpty else { return nil }
        return samples.filter { $0.t >= start && $0.t < end }.sorted { $0.t < $1.t }
    }

    public static func parseHeartRateMinute(_ point: [String: Any]) -> HRSample? {
        guard let time = JSONExtract.date(from: point["startTime"]) ?? JSONExtract.firstDate(in: point, keys: ["startTime"]),
              let bpm = JSONExtract.firstDouble(in: point["heartRate"] ?? point, keys: [
                  "beatsPerMinuteAvg", "beatsPerMinuteAverage", "averageBeatsPerMinute", "avgBeatsPerMinute", "bpmAvg", "average", "avg",
              ]), bpm.isFinite, bpm > 0 else { return nil }
        return HRSample(t: Date(timeIntervalSince1970: (time.timeIntervalSince1970 / 60).rounded(.down) * 60), bpm: bpm)
    }

    private func fetchPaginated(type: String, filter: String, reconcile: Bool) async throws -> [[String: Any]] {
        var results: [[String: Any]] = []
        var pageToken: String?
        var pages = 0

        repeat {
            var query: [URLQueryItem] = [
                URLQueryItem(name: "filter", value: filter),
                URLQueryItem(name: "pageSize", value: "10000"),
            ]
            if let pageToken {
                query.append(URLQueryItem(name: "pageToken", value: pageToken))
            }
            let suffix = reconcile ? ":reconcile" : ""
            let json = try await getJSON(path: "/users/me/dataTypes/\(type)/dataPoints\(suffix)", query: query)
            let points = (json["dataPoints"] as? [[String: Any]])
                ?? (json["data_points"] as? [[String: Any]])
                ?? []
            results.append(contentsOf: points)
            pageToken = json["nextPageToken"] as? String
            pages += 1
        } while pageToken != nil && pages < Self.maximumPages
        // Ein abgeschnittenes Ergebnis darf nicht als vollständig durchgehen.
        guard pageToken == nil else { throw APIError.badResponse(PulseLanguage.text("Mehr als \(Self.maximumPages) Seiten für \(type)", "More than \(Self.maximumPages) pages for \(type)")) }

        return results
    }

    private func knownVariant(for type: String) -> ReadVariant? {
        lock.lock()
        defer { lock.unlock() }
        return workingVariant[type]
    }

    private func setKnownVariant(_ variant: ReadVariant, for type: String) {
        lock.lock()
        workingVariant[type] = variant
        lock.unlock()
    }

    // MARK: - Typisierte Abfragen

    /// Sample-Datentypen (Herzfrequenz, HRV, SpO2, Atemfrequenz, Temperatur …).
    public func fetchSamples(
        type: String,
        payloadKey: String,
        valueKeys: [String],
        start: Date,
        end: Date,
        filterField: String = "sample_time.physical_time",
        timeKeys: [String] = ["physicalTime", "startTime", "time", "endTime", "date"]
    ) async throws -> [SamplePoint] {
        try await fetchSamplesDetailed(
            type: type,
            payloadKey: payloadKey,
            valueKeys: valueKeys,
            start: start,
            end: end,
            filterField: filterField,
            timeKeys: timeKeys
        ).samples
    }

    /// Wie `fetchSamples`, liefert zusätzlich die Zahl der **rohen** Datenpunkte.
    /// Damit lässt sich im Sync-Protokoll unterscheiden, ob Google gar nichts
    /// geliefert hat (rawCount 0) oder ob wir die Werte nicht dekodieren konnten
    /// (rawCount > 0, samples leer → Feldname stimmt nicht).
    public func fetchSamplesDetailed(
        type: String,
        payloadKey: String,
        valueKeys: [String],
        start: Date,
        end: Date,
        filterField: String = "sample_time.physical_time",
        timeKeys: [String] = ["physicalTime", "startTime", "time", "endTime", "date"]
    ) async throws -> (samples: [SamplePoint], rawCount: Int) {
        let points = try await fetchRawDataPoints(
            type: type,
            payloadKey: payloadKey,
            filterField: filterField,
            start: start,
            end: end
        )
        let samples = points.compactMap { point -> SamplePoint? in
            let payload = (point[payloadKey] as? [String: Any]) ?? point
            guard let value = JSONExtract.firstDouble(in: payload, keys: valueKeys),
                  let time = JSONExtract.firstDate(in: payload, keys: timeKeys),
                  time >= start, time < end else {
                return nil
            }
            return SamplePoint(time: time, value: value, end: JSONExtract.firstDate(in: payload, keys: ["endTime"]))
        }
        .sorted { $0.time < $1.time }
        return (samples, points.count)
    }

    /// Tagesdatentypen (z.B. resting-heart-rate) → Werte je "yyyy-MM-dd".
    public func fetchDailyValues(
        type: String,
        payloadKey: String,
        valueKeys: [String],
        start: Date,
        end: Date
    ) async throws -> [String: Double] {
        let points = try await fetchRawDataPoints(
            type: type,
            payloadKey: payloadKey,
            filterField: "date",
            start: start,
            end: end,
            timeFormat: .civilDate
        )
        var result: [String: Double] = [:]
        for point in points {
            let payload = (point[payloadKey] as? [String: Any]) ?? point
            guard let value = JSONExtract.firstDouble(in: payload, keys: valueKeys) else { continue }
            var dateKey = JSONExtract.firstString(in: payload, keys: ["date"])
            if dateKey == nil, let time = JSONExtract.firstDate(in: payload, keys: ["physicalTime", "startTime"]) {
                dateKey = DayKey.string(from: time)
            }
            if let dateKey {
                result[String(dateKey.prefix(10))] = value
            }
        }
        return result
    }

    /// Schlaf-Sessions inkl. Phasen.
    public func fetchSleepSessions(start: Date, end: Date) async throws -> [SleepSession] {
        let points = try await fetchRawDataPoints(
            type: "sleep",
            payloadKey: "sleep",
            filterField: "interval.end_time",
            start: start,
            end: end
        )
        return points.compactMap { Self.parseSleep($0) }
    }

    public static func parseSleep(_ point: [String: Any]) -> SleepSession? {
        let payload = (point["sleep"] as? [String: Any]) ?? point
        let interval = (payload["interval"] as? [String: Any]) ?? [:]
        guard let start = JSONExtract.date(from: interval["startTime"]) ?? JSONExtract.firstDate(in: payload, keys: ["startTime"]),
              let end = JSONExtract.date(from: interval["endTime"]) ?? JSONExtract.firstDate(in: payload, keys: ["endTime"]),
              end > start else {
            return nil
        }

        var stages: [StageSpan] = []
        if let stageArray = payload["stages"] as? [[String: Any]] {
            for stage in stageArray {
                guard let s = JSONExtract.date(from: stage["startTime"]),
                      let e = JSONExtract.date(from: stage["endTime"]),
                      e > s else {
                    continue
                }
                let type = (stage["type"] as? String) ?? "UNKNOWN"
                stages.append(StageSpan(stage: SleepStage(apiValue: type), start: s, end: e))
            }
            stages.sort { $0.start < $1.start }
        }

        let summary = (payload["summary"] as? [String: Any]) ?? [:]
        var minutesAsleep = JSONExtract.firstDouble(in: summary, keys: ["minutesAsleep", "totalMinutesAsleep"])
        if minutesAsleep == nil {
            let fromStages = stages.filter { $0.stage.isAsleep }.reduce(0) { $0 + $1.minutes }
            minutesAsleep = fromStages > 0 ? fromStages : end.timeIntervalSince(start) / 60 * 0.92
        }
        var minutesAwake = JSONExtract.firstDouble(in: summary, keys: ["minutesAwake"])
        if minutesAwake == nil {
            let fromStages = stages.filter { $0.stage == .awake }.reduce(0) { $0 + $1.minutes }
            minutesAwake = fromStages
        }

        let id = (point["name"] as? String) ?? "sleep-\(Int(start.timeIntervalSince1970))"
        let isMain = (payload["isMainSleep"] as? Bool) ?? false

        return SleepSession(
            id: id,
            start: start,
            end: end,
            minutesAsleep: minutesAsleep ?? 0,
            minutesAwake: minutesAwake ?? 0,
            stages: stages,
            isMainSleep: isMain
        )
    }

    /// Workout-/Exercise-Sessions.
    public func fetchExerciseSessions(start: Date, end: Date) async throws -> [Workout] {
        // Exercise ist filterbar nur über interval.civil_start_time (Zivilzeit,
        // ISO ohne Z, nur >=/<). Der listFrom-Lesepfad nutzt genau dieses `>=`.
        let points = try await fetchRawDataPoints(
            type: "exercise",
            payloadKey: "exercise",
            filterField: "interval.civil_start_time",
            start: start,
            end: end,
            timeFormat: .civilDateTime
        )
        return points.compactMap { Self.parseExercise($0) }
    }

    public static func parseExercise(_ point: [String: Any]) -> Workout? {
        let payload = (point["exercise"] as? [String: Any]) ?? point
        // Zeitintervall: Google nennt es "interval"; ältere Fixtures "sessionTimeInterval".
        let interval = (payload["interval"] as? [String: Any])
            ?? (payload["sessionTimeInterval"] as? [String: Any]) ?? [:]
        guard let start = JSONExtract.date(from: interval["startTime"]) ?? JSONExtract.firstDate(in: payload, keys: ["startTime"]),
              let end = JSONExtract.date(from: interval["endTime"]) ?? JSONExtract.firstDate(in: payload, keys: ["endTime"]) else {
            return nil
        }
        // `displayName` und `exerciseType` sind die dokumentierten Felder.
        let type = payload["exerciseType"] as? String
        let name = [payload["displayName"], payload["activityName"], payload["activityType"], payload["name"]]
            .compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
            ?? type.map { $0.replacingOccurrences(of: "_", with: " ").capitalized }
            ?? "Workout"
        let avgHR = JSONExtract.firstDouble(in: payload, keys: ["averageHeartRateBeatsPerMinute", "averageHeartRate", "avgHeartRate", "averageHeartRateBpm"])
        let calories = JSONExtract.firstDouble(in: payload, keys: ["caloriesKcal", "calories", "caloriesBurned", "activeCalories"])
        let summary = payload["metricsSummary"] as? [String: Any]
        let distance = JSONExtract.double(from: summary?["distanceMillimeters"]).map { $0 / 1000 }
        let id = (point["name"] as? String) ?? "\(start.timeIntervalSince1970)-\(name)"
        return Workout(id: id, name: name, start: start, end: end, averageHR: avgHR.flatMap { $0 > 0 ? $0 : nil }, calories: calories,
                       type: type, distanceMeters: distance.flatMap { $0 > 0 ? $0 : nil })
    }

    /// Nutzerprofil (Name, Geburtstag falls freigegeben).
    public func fetchProfile() async throws -> UserProfile {
        let json = try await getJSON(path: "/users/me/profile", query: [])
        let payload = (json["profile"] as? [String: Any]) ?? json
        let name = (payload["displayName"] as? String) ?? (payload["fullName"] as? String)
        let birthday = JSONExtract.firstString(in: payload, keys: ["birthday", "dateOfBirth"])
        let genderString = JSONExtract.firstString(in: payload, keys: ["gender", "sex", "biologicalSex"])
        return UserProfile(displayName: name, birthday: birthday, sex: BiologicalSex(apiValue: genderString))
    }

    // MARK: - HTTP

    private func getJSON(path: String, query: [URLQueryItem], body: [String: Any]? = nil) async throws -> [String: Any] {
        guard var components = URLComponents(url: Self.baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false) else {
            throw APIError.badResponse(PulseLanguage.text("Ungültiger Pfad", "Invalid path"))
        }
        // ":reconcile" darf nicht als Pfadsegment encodiert werden
        components.path = components.path.replacingOccurrences(of: "%3A", with: ":")
        if !query.isEmpty {
            components.queryItems = query
        }
        guard let url = components.url else {
            throw APIError.badResponse(PulseLanguage.text("Ungültige URL", "Invalid URL"))
        }

        var attempt = 0
        var didRefresh = false
        while true {
            await throttle()
            let token = try await auth.validAccessToken(config: config)
            var request = URLRequest(url: url)
            request.httpMethod = body == nil ? "GET" : "POST"
            if let body {
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch {
                throw APIError.badResponse(error.localizedDescription)
            }
            guard let http = response as? HTTPURLResponse else {
                throw APIError.badResponse(PulseLanguage.text("Keine HTTP-Antwort", "No HTTP response"))
            }

            switch http.statusCode {
            case 200..<300:
                guard let object = try? JSONSerialization.jsonObject(with: data),
                      let dict = object as? [String: Any] else {
                    throw APIError.badResponse(PulseLanguage.text("Kein JSON-Objekt", "Not a JSON object"))
                }
                return dict
            case 401 where !didRefresh:
                didRefresh = true
                _ = try await auth.refresh(config: config)
                continue
            case 429:
                // Minuten-Quota erreicht: ALLE Tasks global ausbremsen und
                // großzügiger erneut versuchen — der Sync soll sich aufs
                // erlaubte Tempo einpendeln, nicht scheitern.
                guard attempt < 5 else {
                    throw APIError.http(http.statusCode, Self.bodyExcerpt(data))
                }
                let delay = Self.retryDelay(
                    attempt: attempt,
                    retryAfterHeader: http.value(forHTTPHeaderField: "Retry-After")
                )
                imposeCooldown(delay)
                attempt += 1
                continue
            case 500, 502, 503, 504:
                guard attempt < 3 else {
                    throw APIError.http(http.statusCode, Self.bodyExcerpt(data))
                }
                let delay = Self.retryDelay(
                    attempt: attempt,
                    retryAfterHeader: http.value(forHTTPHeaderField: "Retry-After")
                )
                try await Task.sleep(nanoseconds: UInt64(min(delay, 30) * 1_000_000_000))
                attempt += 1
                continue
            default:
                throw APIError.http(http.statusCode, Self.bodyExcerpt(data))
            }
        }
    }

    private static func bodyExcerpt(_ data: Data) -> String {
        String(String(data: data, encoding: .utf8)?.prefix(300) ?? "")
    }

    // MARK: - Drossel & Backoff

    /// Reserviert den nächsten Request-Slot und wartet, bis er frei ist.
    private func throttle() async {
        let wait: TimeInterval = {
            lock.lock()
            defer { lock.unlock() }
            let now = Date()
            let slot = max(nextAllowedRequest, now)
            nextAllowedRequest = slot.addingTimeInterval(minRequestInterval)
            return slot.timeIntervalSince(now)
        }()
        if wait > 0 {
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        }
    }

    /// Nach einem 429: alle weiteren Requests global um `delay` verschieben.
    private func imposeCooldown(_ delay: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        let until = Date().addingTimeInterval(delay)
        if until > nextAllowedRequest {
            nextAllowedRequest = until
        }
    }

    /// Wartezeit für einen Retry: Retry-After-Header, sonst exponentiell (2,4,8…), Kappung 60 s.
    public static func retryDelay(attempt: Int, retryAfterHeader: String?) -> TimeInterval {
        if let header = retryAfterHeader, let seconds = Double(header), seconds > 0 {
            return min(seconds, 60)
        }
        return min(pow(2, Double(attempt + 1)), 60)
    }
}
