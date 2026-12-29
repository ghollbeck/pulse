import Foundation
import PulseCore

// GitHub-Backup gegen einen nachgebauten Server: kein Netz, kein echtes Token.

private let fakeToken = "github_pat_SELFTEST0000000000_geheim"

/// Kleines GitHub im Speicher: Commits, Bäume, ein Branch.
private final class FakeGitHub: @unchecked Sendable {
    static let shared = FakeGitHub()
    private let lock = NSLock()

    var isPrivate = true
    var visibility = "private"
    var fork = false
    var fullName = "tester/pulse-health-data"
    var trees: [String: [String: String]] = [:]
    var commits: [String: String] = [:]
    var head: String?
    var counter = 0
    var requests: [(method: String, path: String, url: String, auth: String?)] = []
    /// Läuft vor der Antwort; ein Rückgabewert ersetzt sie.
    var intercept: ((String, String) -> (Int, String, [String: String])?)?
    var offline = false

    func reset() {
        isPrivate = true; visibility = "private"; fork = false; fullName = "tester/pulse-health-data"
        trees = [:]; commits = [:]; head = nil; counter = 0; requests = []; intercept = nil; offline = false
    }

    var files: [String: String] { head.flatMap { commits[$0] }.flatMap { trees[$0] } ?? [:] }
    var writes: Int { requests.filter { $0.method != "GET" }.count }

    func id() -> String { counter += 1; return String(format: "%040x", counter) }

    func commit(_ files: [String: String]) {
        let tree = id(), commit = id()
        trees[tree] = files
        commits[commit] = tree
        head = commit
    }

    func respond(_ request: URLRequest, body: Data) -> (Int, Data, [String: String]) {
        lock.lock()
        defer { lock.unlock() }
        let method = request.httpMethod ?? "GET"
        let path = request.url!.path
        requests.append((method, path, request.url!.absoluteString, request.value(forHTTPHeaderField: "Authorization")))
        if let (code, text, headers) = intercept?(method, path) { return (code, Data(text.utf8), headers) }
        func json(_ code: Int, _ object: Any) -> (Int, Data, [String: String]) {
            (code, try! JSONSerialization.data(withJSONObject: object), [:])
        }
        let input = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        let info: [String: Any] = [
            "id": 1, "full_name": fullName, "private": isPrivate, "visibility": visibility,
            "fork": fork, "archived": false, "default_branch": "main",
        ]
        let root = "/repos/tester/pulse-health-data"
        if path == "/user" { return json(200, ["login": "tester"]) }
        if path == "/user/repos" { return method == "POST" ? json(201, info) : json(200, [info]) }
        if path == root { return json(200, info) }
        guard path.hasPrefix(root + "/") else { return json(404, ["message": "Not Found"]) }
        let rest = String(path.dropFirst(root.count + 1))

        if rest.hasPrefix("contents/") {
            let file = String(rest.dropFirst(9))
            if method == "PUT" {
                guard head == nil else { return json(422, ["message": "sha wasn't supplied"]) }
                commit([file: String(decoding: Data(base64Encoded: input["content"] as! String)!, as: UTF8.self)])
                return json(201, ["commit": ["sha": head!]])
            }
            guard let text = files[file] else { return json(404, [:]) }
            return (200, Data(text.utf8), [:])
        }
        guard let head else { return json(409, ["message": "Git Repository is empty."]) }
        if rest == "git/ref/heads/main" { return json(200, ["object": ["sha": head]]) }
        if method == "GET", rest.hasPrefix("git/commits/") {
            return json(200, ["tree": ["sha": commits[String(rest.dropFirst(12))]!]])
        }
        if method == "GET", rest.hasPrefix("git/trees/") {
            let tree = trees[String(rest.dropFirst(10))]!
            return json(200, ["truncated": false, "tree": tree.keys.map { ["path": $0] }])
        }
        if rest == "git/trees" {
            var tree = trees[input["base_tree"] as! String]!
            for entry in input["tree"] as! [[String: Any]] { tree[entry["path"] as! String] = entry["content"] as? String }
            let new = id()
            trees[new] = tree
            return json(201, ["sha": new])
        }
        if rest == "git/commits" {
            let new = id()
            commits[new] = input["tree"] as? String
            parents[new] = (input["parents"] as? [String])?.first
            return json(201, ["sha": new])
        }
        if method == "PATCH", rest == "git/refs/heads/main" {
            let sha = input["sha"] as! String
            guard input["force"] as? Bool == false, parents[sha] == head else {
                return json(422, ["message": "Update is not a fast forward"])
            }
            self.head = sha
            return json(200, ["object": ["sha": sha]])
        }
        return json(404, [:])
    }

    var parents: [String: String] = [:]
}

private final class FakeGitHubProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        if FakeGitHub.shared.offline {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65536)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
                body.append(buffer, count: count)
            }
            stream.close()
        }
        let (code, data, headers) = FakeGitHub.shared.respond(request, body: body)
        let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class Box<T>: @unchecked Sendable { var value: T?; init() {} }

private func waitFor<T>(_ work: @escaping @Sendable () async throws -> T) -> Result<T, Error> {
    let box = Box<Result<T, Error>>()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        do { box.value = .success(try await work()) } catch { box.value = .failure(error) }
        done.signal()
    }
    done.wait()
    return box.value!
}

private func makeClient() -> GitHubClient {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [FakeGitHubProtocol.self]
    return try! GitHubClient(token: fakeToken, configuration: configuration, retryDelay: 0)
}

func runGitHubBackupTests() {
    let server = FakeGitHub.shared
    var seenErrors: [GitHubError] = []

    let today = DayKey.today()
    let recentKey = DayKey.addDays(today, -1)
    let oldKey = DayKey.addDays(today, -40)

    func record(_ key: String, hr: Int = 60, hrv: Int = 5, steps: Int = 8000, bpm: Double = 60) -> DayRecord {
        var record = DayRecord(date: key)
        let start = DayKey.date(from: key)!
        record.steps = steps
        record.restingHR = 52
        record.hrvRmssd = 48.123456
        record.hrSamples = (0..<hr).map { HRSample(t: start.addingTimeInterval(Double($0) * 60), bpm: bpm) }
        record.hrvSamples = hrv == 0 ? nil : (0..<hrv).map {
            HRVSample(t: start.addingTimeInterval(Double($0) * 300), rmssd: 45)
        }
        record.sleepSessions = [SleepSession(
            id: "s-\(key)", start: start, end: start.addingTimeInterval(7 * 3600), minutesAsleep: 400, minutesAwake: 20,
            stages: [StageSpan(stage: .deep, start: start, end: start.addingTimeInterval(3600))]
        )]
        record.workouts = [Workout(id: "w-\(key)", name: "Run", start: start, end: start.addingTimeInterval(1800), strain: 9)]
        return record
    }
    func input(_ records: [DayRecord], demo: Bool = false, zone: String = "Europe/Zurich") -> ExportInput {
        var scores: [String: ExportScores] = [:]
        for record in records {
            let strain = StrainEngine.dayStrain(record: record, restingHR: record.restingHR)
            scores[record.date] = ExportScores(record: record, recovery: nil, strain: strain, sleep: nil, age: nil)
        }
        return ExportInput(
            days: Dictionary(uniqueKeysWithValues: records.map { ($0.date, $0) }), scores: scores,
            scoresReliableFrom: DayKey.addDays(today, -20),
            settings: ExportSettings(age: 30, sex: .unspecified, maxHeartRate: 187, baseSleepNeedMinutes: 456),
            isDemo: demo, timeZone: TimeZone(identifier: zone)!
        )
    }
    func upload(_ input: ExportInput, repo: String = "pulse-health-data", batch: Int = 2_000_000) -> Result<GitHubUploadResult, GitHubError> {
        let name = try! GitHubRepoName(parsing: repo, defaultOwner: "tester")
        let result = waitFor { try await GitHubUploader(client: makeClient(), repo: name, maxBatchBytes: batch).upload(input) }
        switch result {
        case .success(let value): return .success(value)
        case .failure(let error):
            seenErrors.append(error as! GitHubError)
            return .failure(error as! GitHubError)
        }
    }
    func path(_ key: String) -> String { "data/days/\(key.prefix(4))/\(key).json" }
    func day(_ key: String) -> [String: Any] {
        let text = server.files[path(key)] ?? "{}"
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    }
    func count(_ key: String, _ list: String) -> Int { (day(key)[list] as? [Any])?.count ?? -1 }

    section("GitHub-Backup: Sicherheitsregeln")
    server.reset()
    server.commit(["README.md": "x"])
    server.isPrivate = false
    server.visibility = "public"
    check(upload(input([record(recentKey)])) == .failure(.repositoryNotPrivate) && server.writes == 0, "Öffentliches Repository abgelehnt, nichts geschrieben")
    server.isPrivate = true
    server.visibility = "internal"
    check(upload(input([record(recentKey)])) == .failure(.repositoryNotPrivate) && server.writes == 0, "„internal“ gilt nicht als privat")
    server.intercept = { method, path in
        method == "GET" && path.hasSuffix("/pulse-health-data") ? (200, #"{"id":1,"full_name":"tester/pulse-health-data"}"#, [:]) : nil
    }
    check(upload(input([record(recentKey)])) == .failure(.repositoryNotPrivate) && server.writes == 0, "Antwort ohne private-Feld gilt als nicht privat")

    server.reset()
    check(upload(input([record(recentKey)]), repo: "GHollbeck/Pulse") == .failure(.ownFork) && server.requests.isEmpty, "Eigener Fork per Name abgelehnt, ohne Anfrage")
    server.fork = true
    check(upload(input([record(recentKey)])) == .failure(.ownFork) && server.writes == 0, "Jeder Fork abgelehnt")
    server.reset()
    server.fullName = "tester/anderes"
    check(upload(input([record(recentKey)])) == .failure(.repositoryMismatch) && server.writes == 0, "Umbenanntes Repository abgelehnt")
    server.reset()
    check(upload(input([record(recentKey)], demo: true)) == .failure(.demoData) && server.requests.isEmpty, "Demo-Daten abgelehnt, ohne Anfrage")
    check(upload(input([DayRecord(date: recentKey)])) == .failure(.noData), "Leere Tage werden nicht hochgeladen")

    // Wird das Repository während des Uploads öffentlich, bleibt der Branch stehen.
    server.reset()
    server.commit(["README.md": "fremd"])
    let headBefore = server.head
    server.intercept = { method, path in
        if method == "POST", path.hasSuffix("/git/commits") { server.isPrivate = false }
        return nil
    }
    check(upload(input([record(recentKey)])) == .failure(.repositoryNotPrivate) && server.head == headBefore, "Mittendrin öffentlich geworden: Branch unverändert")

    section("GitHub-Backup: Upload")
    server.reset()
    let old = record(oldKey, hr: 100)
    let recent = record(recentKey)
    let first = try? upload(input([old, recent])).get()
    check(first?.uploadedDays == 2 && first?.commit != nil, "Leeres Repository: beide Tage hochgeladen")
    check(Set(server.files.keys) == ["README.md", "data/daily.csv", "data/manifest.json", path(oldKey), path(recentKey)], "Dateien wie dokumentiert")
    check(count(oldKey, "heartRateSamples") == 100 && count(oldKey, "hrvSamples") == 5 && count(oldKey, "sleep") == 1 && count(oldKey, "workouts") == 1, "Tagesdatei enthält Puls, HRV, Schlaf und Workouts")
    let csvLines = (server.files["data/daily.csv"] ?? "").split(separator: "\n")
    check(csvLines.count == 3 && Set(csvLines.map { $0.filter { $0 == "," }.count }).count == 1, "CSV: Kopfzeile und eine Zeile je Tag, gleich viele Spalten")

    let writesBefore = server.writes
    let second = try? upload(input([old, recent])).get()
    check(second?.commit == nil && second?.unchangedDays == 2 && server.writes == writesBefore, "Unveränderte Tage übersprungen, kein Commit")
    let travelled = try? upload(input([old, recent], zone: "Asia/Tokyo")).get()
    check(travelled?.commit == nil, "Zeitzonenwechsel schreibt alte Tage nicht neu")

    let oldFile = server.files[path(oldKey)]
    var pruned = old
    pruned.hrSamples = []
    pruned.hrvSamples = nil
    pruned.workouts[0].strain = 1
    let changedRecent = record(recentKey, steps: 9000)
    let third = try? upload(input([pruned, changedRecent])).get()
    check(third?.uploadedDays == 1 && server.files[path(oldKey)] == oldFile, "Gekürzter Tag überschreibt den vollständigen nicht")
    check((day(recentKey)["daily"] as? [String: Any])?["steps"] as? Int == 9000, "Geänderter Tag wird aktualisiert")
    check((server.files["data/daily.csv"] ?? "").contains("9000"), "CSV-Zeile folgt dem geänderten Tag")

    let oldScores = day(oldKey)["scores"] as? NSDictionary
    pruned.steps = 1234
    _ = upload(input([pruned, changedRecent]))
    check(count(oldKey, "heartRateSamples") == 100 && count(oldKey, "hrvSamples") == 5, "Neuer Wert an gekürztem Tag: Messreihen bleiben")
    check((day(oldKey)["daily"] as? [String: Any])?["steps"] as? Int == 1234 && day(oldKey)["scores"] as? NSDictionary == oldScores, "… der Wert wird ergänzt, die alten Scores bleiben")

    // Manifest verloren: Tagesdateien müssen trotzdem geschützt sein.
    var withoutManifest = server.files
    withoutManifest["data/manifest.json"] = nil
    withoutManifest["README.md"] = "Meine eigene Beschreibung"
    withoutManifest["notizen.txt"] = "bleibt"
    server.commit(withoutManifest)
    _ = upload(input([pruned, changedRecent]))
    check(count(oldKey, "heartRateSamples") == 100 && server.files["data/manifest.json"] != nil, "Auch ohne Manifest bleibt der vollständige Tag")
    check(server.files["README.md"] == "Meine eigene Beschreibung" && server.files["data/README.md"] != nil && server.files["notizen.txt"] == "bleibt", "Fremde Dateien und README bleiben stehen")

    // App neu installiert: nur ein Tag lokal, die übrigen CSV-Zeilen bleiben.
    _ = upload(input([record(recentKey, steps: 9500)]))
    check((server.files["data/daily.csv"] ?? "").contains(oldKey), "CSV behält Tage, die lokal fehlen")

    var broken = server.files
    broken[path(recentKey)] = "{kaputt"
    server.commit(broken)
    let skipped = try? upload(input([record(recentKey, steps: 9600)])).get()
    check(skipped?.skippedDays == 1 && server.files[path(recentKey)] == "{kaputt", "Unlesbare Tagesdatei wird nicht überschrieben")

    server.reset()
    let many = (1...6).map { record(DayKey.addDays(today, -$0)) }
    _ = upload(input(many), batch: 5000)
    let treeCalls = server.requests.filter { $0.path.hasSuffix("/git/trees") && $0.method == "POST" }.count
    check(treeCalls > 1 && server.files.keys.filter { $0.hasPrefix("data/days/") }.count == 6, "Große Uploads in Teilen, trotzdem ein Commit")

    section("GitHub-Backup: Störungen")
    server.reset()
    server.commit(["README.md": "x"])
    var moved = false
    server.intercept = { method, _ in
        if method == "PATCH", !moved {
            moved = true
            server.commit(["README.md": "x", "fremd.txt": "von woanders"])
        }
        return nil
    }
    let afterMove = try? upload(input([recent])).get()
    check(moved && afterMove?.uploadedDays == 1 && server.files["fremd.txt"] != nil && server.files[path(recentKey)] != nil, "Verschobener Branch: einmal wiederholt, fremder Commit bleibt")
    server.reset()
    server.commit(["README.md": "x"])
    server.intercept = { method, _ in
        if method == "PATCH" { server.commit(["README.md": "x"]) }
        return nil
    }
    check(upload(input([recent])) == .failure(.conflict) && server.requests.filter { $0.method == "PATCH" }.count == 2, "Ständig verschoben: nach dem zweiten Versuch Schluss")

    func failing(_ code: Int, _ headers: [String: String] = [:], on step: String = "/git/trees") -> Result<GitHubUploadResult, GitHubError> {
        server.reset()
        server.commit(["README.md": "x"])
        let before = server.head
        // Der Server spiegelt das Token zurück: es darf trotzdem nirgends auftauchen.
        server.intercept = { method, path in
            method != "GET" && path.contains(step) ? (code, "{\"message\":\"\(fakeToken)\"}", headers) : nil
        }
        let result = upload(input([recent]))
        check(server.head == before, "HTTP \(code) bei \(step): Repository unverändert")
        return result
    }
    check(failing(401) == .failure(.unauthorized), "401 → Token ungültig")
    check(failing(403) == .failure(.forbidden), "403 → Berechtigung fehlt")
    check(failing(404) == .failure(.forbidden), "404 beim Schreiben → Berechtigung fehlt")
    check(failing(409) == .failure(.rejected(409)), "409 → abgelehnt")
    check(failing(422, on: "/git/refs") == .failure(.rejected(422)), "422 ohne Branch-Bewegung → abgelehnt statt Endlosschleife")
    check(failing(503) == .failure(.server(503)), "503 → Störung")
    if case .failure(.rateLimited(let until?)) = failing(403, ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "4000000000"]) {
        check(until.timeIntervalSince1970 == 4_000_000_000, "Anfragelimit mit Uhrzeit erkannt")
    } else {
        check(false, "Anfragelimit mit Uhrzeit erkannt")
    }
    server.reset()
    server.intercept = { _, _ in (404, "{}", [:]) }
    check(upload(input([recent])) == .failure(.repositoryNotFound), "Unbekanntes Repository → 404")
    server.reset()
    server.intercept = { _, _ in (301, "{}", ["Location": "https://example.com/boese"]) }
    check(upload(input([recent])) == .failure(.repositoryMismatch) && server.requests.allSatisfy { $0.url.hasPrefix("https://api.github.com/") }, "Weiterleitungen werden nicht verfolgt")
    server.reset()
    server.offline = true
    check(upload(input([recent])) == .failure(.offline), "Offline erkannt")

    section("GitHub-Backup: Wege, Journal, Termine")
    server.reset()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let tracks = TrackStore(directory: folder)
    let noon = DayKey.date(from: recentKey)!.addingTimeInterval(12 * 3600)
    _ = tracks.append([
        TrackPoint(t: noon, lat: 47.1, lon: 8.1, accuracy: 5, speed: 1.2, altitude: 400),
        TrackPoint(t: noon.addingTimeInterval(10), lat: 47.2, lon: 8.2, accuracy: 5),
    ])
    let routePath = "data/routes/\(recentKey.prefix(4))/\(recentKey).csv"
    let early = CalendarEvent(id: "a", calendarID: "c", title: "Pitch, \"big\"\none", start: noon, end: noon.addingTimeInterval(3600))
    var full = input([recent])
    full.extras = ExportExtras.routes(tracks) + [
        ExportExtras.journal([recentKey: JournalEntry(date: recentKey, factors: [.stress, .alcohol])]),
        ExportExtras.calendar([early], impacts: [:]),
    ].compactMap { $0 }
    check((try? upload(full).get())?.extraFiles == 3, "Drei weitere Dateien im selben Commit")
    check(server.files[routePath]?.split(separator: "\n").count == 3 && server.files[routePath]?.contains("47.100000,8.100000,5.0,1.20,400.0") == true, "Weg als CSV")
    check(server.files["data/journal.csv"]?.contains("\(recentKey),alcohol;stress") == true, "Journal")
    check(server.files["data/calendar.csv"]?.split(separator: "\n").count == 2 && server.files["data/calendar.csv"]?.contains(#""Pitch, ""big"" one""#) == true, "Titel mit Komma, Anführungszeichen und Umbruch")
    check((try? upload(full).get())?.commit == nil, "Unverändert: kein neuer Commit")
    var plain = input([recent])
    plain.extras = []
    _ = upload(plain)
    check(server.files[routePath] != nil, "Ausgeschaltete Wege bleiben auf GitHub liegen")
    // Neu installiert: Der lokale Weg kennt nur einen neuen Punkt.
    tracks.wipe()
    let fresh = TrackStore(directory: folder)
    _ = fresh.append([TrackPoint(t: noon.addingTimeInterval(20), lat: 47.3, lon: 8.3, accuracy: 5)])
    var again = input([recent])
    again.extras = ExportExtras.routes(fresh)
    _ = upload(again)
    check(server.files[routePath]?.split(separator: "\n").count == 4, "Kürzerer Weg ersetzt den längeren nicht")
    server.isPrivate = false
    server.visibility = "public"
    let commits = server.files
    check((try? upload(full).get()) == nil && server.files == commits, "Wege nie in ein öffentliches Repository")
    let kept = ExportExtra.merge(remote: "key,x\n2025-01-01_a,1\n2026-05-01_b,2\n", local: "key,x\n2026-05-02_c,3\n", replacesFrom: "2026-01-01")
    check(kept == "key,x\n2025-01-01_a,1\n2026-05-02_c,3\n", "Gelöschte Termine verschwinden, ältere bleiben")
    try? FileManager.default.removeItem(at: folder)

    section("GitHub-Backup: Token und Namen")
    server.reset()
    _ = upload(input([recent]))
    check(server.requests.allSatisfy { !$0.url.contains(fakeToken) && $0.auth == "Bearer \(fakeToken)" }, "Token nur im Authorization-Header")
    check(server.files.values.allSatisfy { !$0.contains(fakeToken) }, "Token in keiner Datei")
    let texts = seenErrors.flatMap { [$0.message(.de), $0.message(.en), $0.localizedDescription, "\($0)", String(reflecting: $0)] }
    check(seenErrors.count > 15 && texts.allSatisfy { !$0.contains("SELFTEST") && !$0.contains("geheim") }, "Token in keinem Fehlertext")
    check((try? GitHubClient(token: "kurz")) == nil && (try? GitHubClient(token: fakeToken + "\r\nX: y")) == nil, "Unsinnige Token abgelehnt")
    func name(_ text: String) -> String? { try? GitHubRepoName(parsing: text, defaultOwner: "tester").fullName }
    check(name(" daten ") == "tester/daten" && name("https://github.com/a/b.git") == "a/b" && name("a/b/") == "a/b", "Repository-Namen und Adressen gelesen")
    check(name("a/b/c") == nil && name("../user") == nil && name("a b") == nil && name("") == nil, "Ungültige Namen abgelehnt")
    server.reset()
    server.intercept = { method, path in method == "POST" && path == "/user/repos" ? (403, "{}", [:]) : nil }
    if case .failure(let error) = waitFor({ try await makeClient().createPrivateRepository(name: "x") }) {
        check(error as? GitHubError == .cannotCreateRepository, "Token ohne Anlege-Recht bekommt eine klare Meldung")
    } else {
        check(false, "Token ohne Anlege-Recht bekommt eine klare Meldung")
    }
    server.reset()
}
