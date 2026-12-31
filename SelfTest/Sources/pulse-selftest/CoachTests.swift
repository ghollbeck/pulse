import Foundation
import Security
@testable import PulseCore

// Tests für den Coach: Anmeldung, Strom, Werkzeuge. Alles gegen Attrappen,
// kein Zugriff auf OpenAI.

/// Beantwortet Anfragen aus einer Warteschlange und merkt sie sich.
final class StubProtocol: URLProtocol {
    struct Reply {
        var status = 200
        var headers: [String: String] = [:]
        var chunks: [Data] = []
        var error: URLError?
        var delay: TimeInterval = 0
    }

    struct Seen {
        let url: String
        let authorization: String?
        let body: String
    }

    private static let lock = NSLock()
    private static var replies: [Reply] = []
    private static var requests: [Seen] = []

    static func reset(_ next: [Reply]) {
        lock.withLock {
            replies = next
            requests = []
        }
    }

    static var seen: [Seen] { lock.withLock { requests } }
    static var unused: Int { lock.withLock { replies.count } }

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: configuration)
    }()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { body.append(contentsOf: buffer[..<count]) }
            stream.close()
        }
        let reply: Reply = Self.lock.withLock {
            Self.requests.append(Seen(
                url: request.url!.absoluteString,
                authorization: request.value(forHTTPHeaderField: "Authorization"),
                body: String(decoding: body, as: UTF8.self)
            ))
            return Self.replies.isEmpty ? Reply(status: 599) : Self.replies.removeFirst()
        }
        if reply.delay > 0 { Thread.sleep(forTimeInterval: reply.delay) }
        if let error = reply.error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        reply.chunks.forEach { client?.urlProtocol(self, didLoad: $0) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class MemorySecrets: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]
    func load(_ name: String) -> Data? { lock.withLock { values[name] } }
    func save(_ data: Data, _ name: String) -> Bool { lock.withLock { values[name] = data }; return true }
    func delete(_ name: String) { lock.withLock { values[name] = nil } }
    var isEmpty: Bool { lock.withLock { values.isEmpty } }
}

/// Signiert Test-Tokens mit einem Wegwerf-Schlüssel.
struct TestSigner {
    let key: SecKey
    let kid: String

    init(kid: String = "test") {
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits as String: 2048]
        key = SecKeyCreateRandomKey(attributes as CFDictionary, nil)!
        self.kid = kid
    }

    var jwks: JSONValue {
        // PKCS#1 bei 2048 Bit: feste Köpfe, 257 Byte Modulus mit führender 0, Exponent 65537.
        let der = SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(key)!, nil)! as Data
        let modulus = der.dropFirst(4 + 4 + 1).prefix(256)
        return ["keys": [["kty": "RSA", "kid": .string(kid), "alg": "RS256", "use": "sig", "n": .string(PKCE.base64URL(Data(modulus))), "e": "AQAB"]]]
    }

    func token(_ claims: [String: JSONValue], alg: String = "RS256") -> String {
        let header = JSONValue.object(["alg": .string(alg), "kid": .string(kid)])
        let signed = PKCE.base64URL(header.data) + "." + PKCE.base64URL(JSONValue.object(claims).data)
        let signature = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data(signed.utf8) as CFData, nil)! as Data
        return signed + "." + PKCE.base64URL(signature)
    }
}

func runCoachTests() {
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        await signInTests()
        await tokenTests()
        await loopbackTests()
        streamTests()
        await toolTests()
        await agentTests()
        errorTests()
        chatTests()
        await trainingTests()
        fitnessTests()
        await dietTests()
        await visualTests()
        await weatherTests()
        await loopTests()
        voiceTests()
        done.signal()
    }
    done.wait()
}

private func json(_ value: JSONValue, status: Int = 200) -> StubProtocol.Reply {
    StubProtocol.Reply(status: status, chunks: [value.data])
}

private func thrown<T>(_ work: () async throws -> T) async -> CoachError? {
    do { _ = try await work(); return nil } catch { return error as? CoachError }
}

private func query(_ text: String) -> [String: String] {
    var components = URLComponents()
    components.percentEncodedQuery = text
    return Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
}

private func makeAuth(_ secrets: MemorySecrets) -> ChatGPTAuth {
    ChatGPTAuth(secrets: secrets, session: StubProtocol.session, pause: { _ in })
}

private func claims(_ changes: [String: JSONValue] = [:]) -> [String: JSONValue] {
    let now = Date().timeIntervalSince1970
    let base: [String: JSONValue] = [
        "iss": "https://auth.openai.com", "aud": "oaiapp_1", "sub": "user-1", "nonce": "n1", "email": "a@example.com",
        "iat": .number(now.rounded()), "exp": .number(now.rounded() + 3600),
    ]
    return base.merging(changes) { $1 }
}

private func tokenReply(_ access: String, _ refresh: String, id: String? = nil, scope: String = ChatGPTOAuth.scopes, expiresIn: Double = 3600) -> StubProtocol.Reply {
    var body: [String: JSONValue] = [
        "access_token": .string(access), "refresh_token": .string(refresh), "token_type": "Bearer",
        "expires_in": .number(expiresIn), "scope": .string(scope),
    ]
    if let id { body["id_token"] = .string(id) }
    return json(.object(body))
}

private let signer = TestSigner()

/// Meldet ein Testkonto an; der Access-Token läuft nach `expiresIn` ab.
private func signIn(_ auth: ChatGPTAuth, expiresIn: Double = 3600, scope: String = ChatGPTOAuth.scopes) async throws -> ChatGPTAccount {
    let attempt = ChatGPTOAuth.Attempt(state: "s1", nonce: "n1", pkce: PKCE(verifier: "v"), port: 1455)
    StubProtocol.reset([tokenReply("access-1", "refresh-1", id: signer.token(claims()), scope: scope, expiresIn: expiresIn), json(signer.jwks)])
    return try await auth.finish(.init(code: "c", clientID: "oaiapp_1"), attempt: attempt)
}

// MARK: - Anmeldung

private func signInTests() async {
    section("Coach: Autorisierungs-URL")
    let attempt = ChatGPTOAuth.Attempt(state: "s1", nonce: "n1", pkce: PKCE(verifier: "v"), port: 1455)
    let first = ChatGPTOAuth.authorizationURL(attempt, hostID: "urn:uuid:h")
    let fields = query(first.query(percentEncoded: true) ?? "")
    check(first.absoluteString.hasPrefix("https://auth.openai.com/api/accounts/authorize?"), "Adresse laut Doku")
    check(fields["client_id"] == "dynamic_agent_client" && fields["agent_name_hint"] == "Pulse", "Neue Registrierung mit App-Name")
    check(fields["ext_agent_host_id"] == "urn:uuid:h", "Host-ID dabei")
    check(fields["redirect_uri"] == "http://127.0.0.1:1455/auth/callback", "Rücksprung auf 127.0.0.1")
    check(fields["scope"] == "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct", "Alle Scopes")
    check(fields["resource"] == "https://api.openai.com/v1" && fields["response_type"] == "code", "resource und response_type")
    check(fields["state"] == "s1" && fields["nonce"] == "n1", "state und nonce")
    check(fields["code_challenge_method"] == "S256" && fields["code_challenge"] == PKCE(verifier: "v").challenge, "PKCE S256")
    check(fields["id_token_hint"] == nil && fields["prompt"] == nil, "Kein Hint und kein erzwungener Dialog")
    check(ChatGPTOAuth.Attempt(port: 1).state != ChatGPTOAuth.Attempt(port: 1).state, "state ist zufällig")

    var known = ChatGPTAccount(clientID: "oaiapp_1", subject: "user-1", email: "a+b@example.com")
    known.idToken = "idt"
    let again = ChatGPTOAuth.Attempt(state: "s1", nonce: "n1", pkce: PKCE(), port: 5000, account: known)
    let returning = ChatGPTOAuth.authorizationURL(again, hostID: "h").absoluteString
    let returningFields = query(String(returning.split(separator: "?")[1]))
    check(returningFields["client_id"] == "oaiapp_1" && returningFields["agent_name_hint"] == nil, "Erneute Anmeldung nutzt gespeicherte Client-ID")
    check(returningFields["id_token_hint"] == "idt" && returning.contains("login_hint=a%2Bb%40example.com"), "Hints, „+“ kodiert")

    section("Coach: Callback")
    func parse(_ text: String, _ attempt: ChatGPTOAuth.Attempt) async -> (ChatGPTOAuth.Callback?, CoachError?) {
        let url = URL(string: "http://127.0.0.1:1455/auth/callback?" + text)!
        var result: ChatGPTOAuth.Callback?
        let error = await thrown { result = try ChatGPTOAuth.parseCallback(url, attempt: attempt) }
        return (result, error)
    }
    check(await parse("code=c&state=s1&client_id=oaiapp_1", attempt).0 == .init(code: "c", clientID: "oaiapp_1"), "Gültiger Rücksprung")
    check(await parse("code=c&state=falsch&client_id=oaiapp_1", attempt).1 == .signInFailed("state"), "Falscher state abgelehnt")
    check(await parse("code=c&state=s1&state=s1&client_id=x", attempt).1 == .signInFailed("state"), "Doppelter state abgelehnt")
    check(await parse("error=access_denied&state=s1", attempt).1 == .signInDeclined, "access_denied erkannt")
    check(await parse("error=access_denied&state=falsch", attempt).1 == .signInFailed("state"), "access_denied mit falschem state zählt nicht")
    check(await parse("code=c&state=s1", attempt).1 == .signInFailed("client_id"), "Neue Registrierung ohne Client-ID unvollständig")
    check(await parse("code=c&state=s1&client_id=dynamic_agent_client", attempt).1 == .signInFailed("client_id"), "Platzhalter ist keine Client-ID")
    check(await parse("code=c&state=s1&client_id=a&iss=https://evil.example", attempt).1 == .signInFailed("issuer"), "Fremder Aussteller abgelehnt")
    check(await parse("code=c&state=s1", again).0?.clientID == "oaiapp_1", "Erneute Anmeldung behält Client-ID")
    check(await parse("code=c&state=s1&client_id=andere", again).1 == .signInFailed("client_id"), "Andere Client-ID abgelehnt")

    section("Coach: ID-Token")
    func validate(_ token: String, jwks: JSONValue = signer.jwks) async -> CoachError? {
        await thrown { try IDTokenValidator.validate(token, jwks: jwks, clientID: "oaiapp_1", nonce: "n1") }
    }
    let good = signer.token(claims())
    let identity = try? IDTokenValidator.validate(good, jwks: signer.jwks, clientID: "oaiapp_1", nonce: "n1")
    check(identity == ChatGPTIdentity(subject: "user-1", email: "a@example.com", name: nil), "Gültiges Token")
    check(await validate(TestSigner().token(claims())) == .signInFailed("ID token: signature"), "Fremder Schlüssel mit gleicher kid abgelehnt")
    let parts = good.split(separator: ".")
    let forged = [String(parts[0]), PKCE.base64URL(JSONValue.object(claims(["sub": "user-2"])).data), String(parts[2])].joined(separator: ".")
    check(await validate(forged) == .signInFailed("ID token: signature"), "Veränderter Inhalt abgelehnt")
    check(await validate(signer.token(claims(), alg: "none")) == .signInFailed("ID token: alg"), "alg none abgelehnt")
    check(await validate(signer.token(claims(), alg: "HS256")) == .signInFailed("ID token: alg"), "alg HS256 abgelehnt")
    check(await validate(TestSigner(kid: "x").token(claims())) == .signInFailed("ID token: key"), "Unbekannte kid abgelehnt")
    check(await validate(signer.token(claims(["nonce": "falsch"]))) == .signInFailed("ID token: nonce"), "Falsche nonce abgelehnt")
    check(await validate(signer.token(claims(["aud": "andere"]))) == .signInFailed("ID token: audience"), "Falsche aud abgelehnt")
    check(await validate(signer.token(claims(["aud": ["oaiapp_1", "x"]]))) == .signInFailed("ID token: audience"), "Mehrere aud ohne azp abgelehnt")
    check(await validate(signer.token(claims(["iss": "https://evil.example"]))) == .signInFailed("ID token: issuer"), "Falscher Aussteller abgelehnt")
    check(await validate(signer.token(claims(["exp": 1000]))) == .signInFailed("ID token: expired"), "Abgelaufen abgelehnt")
    check(await validate("a.b") == .signInFailed("ID token: format"), "Kaputtes Token abgelehnt")
}

private func tokenTests() async {
    section("Coach: Tokens")
    let secrets = MemorySecrets()
    let auth = makeAuth(secrets)
    let host = await auth.hostID()
    check(host.hasPrefix("urn:uuid:"), "Host-ID als urn:uuid")
    check(await makeAuth(secrets).hostID() == host, "Host-ID bleibt gleich")

    let account = try? await signIn(auth, expiresIn: 60) // läuft bald ab
    check(account?.planEnabled == true, "Anmeldung abgeschlossen, Tarif erlaubt")
    let exchange = query(StubProtocol.seen.first?.body ?? "")
    check(exchange["grant_type"] == "authorization_code" && exchange["client_id"] == "oaiapp_1" && exchange["code_verifier"] == "v"
        && exchange["redirect_uri"] == "http://127.0.0.1:1455/auth/callback" && exchange["resource"] == "https://api.openai.com/v1", "Code-Tausch vollständig")

    // Zwei gleichzeitige Anfragen, nur eine Erneuerung.
    var slow = tokenReply("access-2", "refresh-2")
    slow.delay = 0.1
    StubProtocol.reset([slow, tokenReply("access-3", "refresh-3")])
    async let one = auth.accessToken()
    async let two = auth.accessToken()
    let both = [try? await one, try? await two]
    check(both == ["access-2", "access-2"], "Gleichzeitige Anfragen teilen eine Erneuerung")
    check(StubProtocol.seen.count == 1, "Refresh-Token nur einmal verwendet")
    let refresh = query(StubProtocol.seen.first?.body ?? "")
    check(refresh["refresh_token"] == "refresh-1" && refresh["client_id"] == "oaiapp_1" && refresh["scope"] == nil, "Erneuerung mit gespeicherter Client-ID, ohne scope")
    check(await makeAuth(secrets).activeAccount?.refreshToken == "refresh-2", "Neuer Refresh-Token gespeichert")

    let next = try? await auth.accessToken(rejected: "access-2")
    check(next == "access-3" && query(StubProtocol.seen.last?.body ?? "")["refresh_token"] == "refresh-2", "Nächste Erneuerung nutzt den neuen Token")
    check((try? await auth.accessToken(rejected: "access-2")) == "access-3" && StubProtocol.unused == 0, "Schon ersetzter Token löst keine weitere aus")

    StubProtocol.reset([json(["error": "temporarily_unavailable"], status: 503)])
    check(await thrown { try await auth.accessToken(rejected: "access-3") } == .server("temporarily_unavailable"), "Serverfehler beim Erneuern")
    check(await auth.activeAccount?.refreshToken == "refresh-3", "… behält die Anmeldung")
    StubProtocol.reset([.init(error: URLError(.notConnectedToInternet))])
    check(await thrown { try await auth.accessToken(rejected: "access-3") } == .offline, "Offline beim Erneuern")
    StubProtocol.reset([json(["error": ["code": "refresh_token_reused"]], status: 400)])
    check(await thrown { try await auth.accessToken(rejected: "access-3") } == .sessionExpired, "Verbrauchter Refresh-Token beendet die Sitzung")
    let expired = await auth.activeAccount
    check(expired?.isSignedIn == false && expired?.clientID == "oaiapp_1" && expired?.idToken != nil, "Client-ID und Hint bleiben für die nächste Anmeldung")

    let limited = makeAuth(MemorySecrets())
    let noPlan = try? await signIn(limited, scope: "openid profile email")
    check(noPlan?.isSignedIn == true && noPlan?.planEnabled == false, "Ohne Tarif-Scope angemeldet, aber nicht freigeschaltet")
    check(await thrown { try await limited.accessToken() } == .planNotEnabled, "… und keine Anfrage möglich")

    // Anderes Konto unter derselben Registrierung
    StubProtocol.reset([tokenReply("a", "r", id: signer.token(claims(["sub": "user-2"]))), json(signer.jwks)])
    let swapped = ChatGPTOAuth.Attempt(state: "s", nonce: "n1", pkce: PKCE(), port: 1, account: noPlan)
    check(await thrown { try await limited.finish(.init(code: "c", clientID: "oaiapp_1"), attempt: swapped) } == .signInFailed("account"), "Fremdes Konto überschreibt nichts")
    check(await limited.activeAccount?.subject == "user-1", "… altes Konto bleibt")

    let leaving = makeAuth(MemorySecrets())
    _ = try? await signIn(leaving)
    StubProtocol.reset([.init(status: 502), .init(status: 200)])
    check(await leaving.signOut("oaiapp_1"), "Abmelden widerruft, mit Wiederholung bei 5xx")
    let revoke = query(StubProtocol.seen.last?.body ?? "")
    check(StubProtocol.seen.last?.url == "https://auth.openai.com/api/accounts/oauth/revoke" && revoke["token"] == "refresh-1"
        && revoke["token_type_hint"] == "refresh_token" && revoke["client_id"] == "oaiapp_1", "Widerruf laut Doku")
    let left = await leaving.accounts.first
    check(left?.isSignedIn == false && left?.idToken == nil && left?.clientID == "oaiapp_1", "Tokens weg, Registrierung bleibt")

    let wipedSecrets = MemorySecrets()
    let wiped = makeAuth(wipedSecrets)
    _ = try? await signIn(wiped)
    StubProtocol.reset([.init(status: 503), .init(status: 503), .init(status: 503)])
    check(await wiped.wipe() == false && wipedSecrets.isEmpty, "Alles löschen leert den Schlüsselbund, meldet offenen Widerruf")
}

private func loopbackTests() async {
    section("Coach: Loopback-Server")
    let server = LoopbackServer(page: "<p>ok</p>")
    let received = MemorySecrets()
    do {
        try await server.start(preferredPort: 0) { url in
            guard url.query()?.contains("state=richtig") == true else { return false }
            return received.save(Data(url.absoluteString.utf8), "url")
        }
        func get(_ path: String, host: String = "127.0.0.1") async -> (Int, String) {
            let url = URL(string: "http://\(host):\(server.port)\(path)")!
            let result = try? await URLSession(configuration: .ephemeral).data(from: url)
            return ((result?.1 as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: result?.0 ?? Data(), as: UTF8.self))
        }
        check(server.port != 0, "Lauscht auf Port \(server.port)")
        check(await get("/anders?state=richtig").0 == 400, "Anderer Pfad abgelehnt")
        check(await get("/auth/callback?state=falsch").0 == 400, "Falscher state wartet weiter")
        check(await get("/auth/callback?state=richtig", host: "localhost").0 != 200, "Falscher Host abgelehnt")
        await server.restart()
        let hit = await get("/auth/callback?code=c&state=richtig")
        check(hit.0 == 200 && hit.1 == "<p>ok</p>", "Rücksprung nach Neustart auf gleichem Port angenommen")
        check(received.load("url").map { String(decoding: $0, as: UTF8.self) }?.hasSuffix("/auth/callback?code=c&state=richtig") == true, "URL vollständig übergeben")
        check(await get("/auth/callback?code=c&state=richtig").0 != 200, "Zweiter Rücksprung zählt nicht")
        server.stop()
        try? await Task.sleep(for: .milliseconds(200))
        check(await get("/auth/callback?state=richtig").0 == 0, "Nach stop() geschlossen")
    } catch {
        check(false, "Loopback-Server startet (\(error))")
    }
}

// MARK: - Strom

private func streamTests() {
    section("Coach: SSE")
    let text = ": ping\r\nevent: a\r\ndata: {\"t\":\"Schläft 😴\"}\r\n\r\ndata: eins\ndata: zwei\n\ndata:ohne\r\rdata: offen"
    let expected = ["{\"t\":\"Schläft 😴\"}", "eins\nzwei", "ohne"]
    let bytes = Array(text.utf8)
    var allEqual = true
    for size in 1...bytes.count {
        var parser = SSEParser()
        var events: [String] = []
        for start in stride(from: 0, to: bytes.count, by: size) {
            events += parser.feed(bytes[start..<min(start + size, bytes.count)])
        }
        allEqual = allEqual && events == expected
    }
    check(allEqual, "Gleiches Ergebnis bei jeder Paketgröße (Umlaute, CRLF, mehrzeilig)")

    section("Coach: Modelle")
    let plan = ResponsesClient.parseModels(["models": [
        ["slug": "b", "display_name": "B", "visibility": "list"], ["slug": "x", "display_name": "X", "visibility": "hide"],
        ["slug": "a", "display_name": "A", "visibility": "list"],
    ]])
    check(plan.map(\.slug) == ["b", "a"], "Tarif: nur sichtbare, Reihenfolge bleibt")
    let key = ResponsesClient.parseModels(["data": [
        ["id": "gpt-5", "created": 1], ["id": "gpt-6", "created": 2], ["id": "gpt-6-2026-01-01", "created": 3],
        ["id": "gpt-6-audio", "created": 4], ["id": "whisper-1", "created": 5],
    ]])
    check(key.map(\.slug) == ["gpt-6", "gpt-5"], "API-Schlüssel: nur Chat-Modelle, neueste zuerst")
}

// MARK: - Werkzeuge

func demoSnapshot(_ language: PulseLanguage = .en) -> CoachSnapshot {
    let days = DemoData.generate(daysBack: 120, seed: 42)
    let strain = days.mapValues { StrainEngine.dayStrain(record: $0, restingHR: $0.restingHR) }
    let sleep = SleepEngine.analyze(days: days, strainByDay: strain.mapValues(\.strain))
    var recovery: [String: RecoveryResult] = [:]
    var history: [DayRecord] = []
    for key in days.keys.sorted() {
        recovery[key] = RecoveryEngine.compute(dateKey: key, today: days[key]!, history: history, sleepPerformance: sleep[key]?.performance)
        history.append(days[key]!)
    }
    return CoachSnapshot(
        days: days, recovery: recovery, sleep: sleep, strain: strain, ages: [:],
        journal: ["2020-01-01": JournalEntry(date: "2020-01-01", factors: [.alcohol])], insights: [], bedtime: nil,
        profile: .init(age: 30, sex: .male, heightCm: 180, weightKg: 75, maxHR: 187, maxHRIsManual: false, baseSleepNeedMinutes: 456),
        language: language, isDemo: true, lastSync: nil
    )
}

private func toolTests() async {
    section("Coach: Werkzeuge")
    let snapshot = demoSnapshot()
    let registry = CoachToolRegistry.standard
    let today = snapshot.today
    func run(_ name: String, _ arguments: JSONValue) async -> (JSONValue, Bool, Int) {
        let result = await registry.run(name: name, namespace: nil, arguments: arguments.text, snapshot: snapshot)
        return (JSONValue.parse(result.output) ?? .null, result.failed, result.output.count)
    }
    func ago(_ days: Int) -> JSONValue { .string(DayKey.addDays(today, -days)) }

    let definitions = registry.definitions.arrayValue ?? []
    check(definitions.allSatisfy { $0["type"]?.stringValue == "namespace" }, "Alle Funktionen in Namespaces")
    let functions = definitions.flatMap { $0["tools"]?.arrayValue ?? [] }
    check(functions.count == registry.tools.count && functions.allSatisfy {
        let parameters = $0["parameters"]
        let names = Set(parameters?["properties"]?.objectValue?.keys.map { $0 } ?? [])
        return $0["strict"] == true && parameters?["additionalProperties"] == false
            && Set(parameters?["required"]?.arrayValue?.compactMap(\.stringValue) ?? []) == names
    }, "Schemas erfüllen den Strict Mode")
    check(!registry.definitions.text.lowercased().contains("location"), "Kein Werkzeug für Standorte")

    let week = await run("get_daily_summaries", ["start_date": ago(6), "end_date": ago(0), "granularity": .null])
    check(week.0["rows"]?.arrayValue?.count == 7 && !week.1, "Tageswerte für 7 Tage")
    let quarter = await run("get_daily_summaries", ["start_date": ago(91), "end_date": ago(0), "granularity": "day"])
    check(!quarter.1 && quarter.2 < 20_000, "92 Tage bleiben kompakt (\(quarter.2) Zeichen)")
    check(await run("get_daily_summaries", ["start_date": ago(119), "end_date": ago(0), "granularity": "week"]).0["rows"]?.arrayValue?.count ?? 0 >= 17, "Wochenmittel")
    check(await run("get_sleep_night", ["date": ago(1)]).0["timeline"]?.arrayValue?.isEmpty == false, "Nacht mit Zeitleiste")
    let heart = await run("get_heart_rate", [
        "start_time": .string(DayKey.addDays(today, -2) + "T00:00"), "end_time": .string(DayKey.addDays(today, -1) + "T00:00"),
    ])
    let points = heart.0["rows"]?.arrayValue?.count ?? 0
    check(points > 20 && points <= 97, "Puls ausgedünnt (\(points) Punkte)")
    check(await run("get_overnight_hrv", ["date": ago(1)]).0["rows"]?.arrayValue?.isEmpty == false, "HRV der Nacht")
    check(await run("get_workouts", ["start_date": ago(30), "end_date": ago(0)]).0["total"]?.doubleValue ?? 0 > 0, "Workouts")
    check(await run("get_health_status", ["date": ago(0)]).0["metrics"]?.arrayValue?.count == 5, "Health Monitor")
    check(await run("get_journal", ["start_date": "2020-01-01", "end_date": "2020-01-02"]).0["days"]?.text.contains("alcohol") == true, "Journal")
    check(await run("get_profile", [:]).0["max_hr"] == 187, "Profil")
    check(await run("analyze_trend", ["metric": "hrv", "start_date": ago(27), "end_date": ago(0)]).0["mean"]?.doubleValue ?? 0 > 0, "Trend")
    check(await run("compare_periods", ["a_start": ago(6), "a_end": ago(0), "b_start": ago(34), "b_end": ago(7)]).0["metrics"]?.arrayValue?.count ?? 0 > 8, "Vergleich")
    let link = await run("correlate_metrics", ["metric_a": "hrv", "metric_b": "recovery", "lag_days": .null, "start_date": ago(90), "end_date": ago(0)])
    check(link.0["r"]?.doubleValue ?? 0 > 0.4, "HRV und Recovery hängen zusammen (r = \(link.0["r"]?.text ?? "?"))")
    check(CoachStats.pearson([1, 2, 3, 4], [2, 4, 6, 8]).map { abs($0 - 1) < 1e-9 } == true, "Pearson von Hand nachgerechnet")

    check(await run("get_sleep_night", ["date": "2026-02-30"]).1, "Unmögliches Datum abgelehnt")
    check(await run("get_sleep_night", [:]).1, "Fehlendes Argument abgelehnt")
    check(await run("get_daily_summaries", ["start_date": ago(0), "end_date": ago(5)]).1, "Verdrehter Zeitraum abgelehnt")
    check(await run("get_daily_summaries", ["start_date": ago(300), "end_date": ago(0)]).1, "Zu langer Zeitraum abgelehnt")
    check(await run("analyze_trend", ["metric": "blutdruck", "start_date": ago(9), "end_date": ago(0)]).1, "Unbekannte Kennzahl abgelehnt")
    check(await registry.run(name: "get_profile", namespace: nil, arguments: "kein json", snapshot: snapshot).failed, "Kaputtes JSON abgelehnt")
    check(await run("get_location", [:]).1, "Unbekanntes Werkzeug abgelehnt")

    section("Coach: Kontext")
    let context = CoachContext.instructions(snapshot)
    check(context.contains(today) && context.contains("DEMO MODE") && context.contains("not a doctor"), "Datum, Demo-Hinweis, Grenzen")
    check(CoachContext.instructions(demoSnapshot(.de)).contains("reply in German"), "Antwortsprache folgt der App")
    check(context.count < 12_000, "Bleibt kompakt (\(context.count) Zeichen)")
    var empty = snapshot
    empty.days = [:]
    check(CoachContext.instructions(empty).contains("no health data yet"), "Ohne Daten sagt er es")
    check(CoachSuggestions.make(snapshot).count == 6 && !CoachSuggestions.make(empty).isEmpty, "Startfragen mit und ohne Daten")
    print("    " + CoachSuggestions.make(snapshot).map(\.text).joined(separator: " | "))
}

// MARK: - Agent

func sse(_ events: [JSONValue], chunk: Int = 7) -> StubProtocol.Reply {
    let bytes = Array(events.map { "event: x\ndata: \($0.text)\n\n" }.joined().utf8)
    return .init(headers: ["Content-Type": "text/event-stream"], chunks: stride(from: 0, to: bytes.count, by: chunk).map {
        Data(bytes[$0..<min($0 + chunk, bytes.count)])
    })
}

func answer(_ text: String) -> [JSONValue] {
    [
        ["type": "response.output_item.added", "output_index": 0, "item": ["type": "message", "phase": "final_answer"]],
        ["type": "response.output_text.delta", "delta": .string(String(text.prefix(3)))],
        ["type": "response.output_text.delta", "delta": .string(String(text.dropFirst(3)))],
        ["type": "response.output_item.done", "output_index": 0, "item": ["type": "message", "role": "assistant", "content": []]],
        ["type": "response.completed", "response": ["status": "completed"]],
    ]
}

func toolCall(_ name: String, _ arguments: String, id: String = "call_1") -> [JSONValue] {
    [
        ["type": "response.output_item.done", "output_index": 1, "item": [
            "type": "function_call", "id": "fc_1", "call_id": .string(id), "namespace": "health_data",
            "name": .string(name), "arguments": .string(arguments), "status": "completed", "caller": .null,
        ]],
        ["type": "response.output_item.done", "output_index": 0, "item": ["type": "reasoning", "id": "rs_1", "summary": [], "encrypted_content": "enc"]],
        ["type": "response.completed", "response": [:]],
    ]
}

private func agentTests() async {
    let snapshot = demoSnapshot()
    let rejections = MemorySecrets()
    func run(_ replies: [StubProtocol.Reply], provider: CoachProvider = .chatGPT, turns: [CoachTurn] = [.init(isUser: true, text: "Wie geht’s?")]) async -> (CoachMessage, CoachError?) {
        StubProtocol.reset(replies)
        let credentials = CoachCredentials(provider: provider) { rejected in
            if let rejected { _ = rejections.save(Data(rejected.utf8), "token") }
            return rejected == nil ? "t1" : "t2"
        }
        let client = ResponsesClient(credentials: credentials, session: StubProtocol.session, pause: { _ in })
        var message = CoachMessage(answerAt: Date())
        let error = await thrown {
            for try await event in CoachAgent(client: client).run(turns: turns, snapshot: snapshot, model: "gpt-test") { message.apply(event) }
        }
        return (message, error)
    }

    section("Coach: Anfrage")
    let plain = await run([sse(answer("Größe 😴 passt"), chunk: 1)], turns: [
        .init(isUser: true, text: "Hallo"), .init(isUser: false, text: "Hi", phase: "final_answer"), .init(isUser: true, text: "Und?"),
    ])
    check(plain.1 == nil && plain.0.answer == "Größe 😴 passt" && plain.0.phase == "final_answer", "Text strömt byteweise korrekt")
    let request = StubProtocol.seen.first
    let body = JSONValue.parse(request?.body ?? "") ?? .null
    check(request?.url == "https://api.openai.com/v1/responses" && request?.authorization == "Bearer t1", "Responses-Adresse und Bearer-Token")
    check(body["store"] == false && body["stream"] == true, "store false, stream true")
    let unsupported = [
        "background", "conversation", "max_output_tokens", "max_tool_calls", "metadata", "moderation", "multi_agent", "prompt",
        "prompt_cache_retention", "safety_identifier", "temperature", "top_logprobs", "top_p", "truncation", "user", "previous_response_id",
    ]
    check(unsupported.allSatisfy { body[$0] == nil }, "Keines der nicht unterstützten Felder")
    check(Set(body.objectValue?.keys.map { $0 } ?? []) == ["model", "instructions", "input", "tools", "tool_choice", "store", "stream"], "Genau die erwarteten Felder")
    let input = body["input"]?.arrayValue ?? []
    check(input.count == 3 && input[1] == ["role": "assistant", "content": "Hi", "phase": "final_answer"], "Verlauf mit phase")
    check(!input.contains { $0["role"] == "system" }, "Keine system-Nachricht")
    check(input.first?["content"] == "Hallo", "Verlauf in Reihenfolge")

    section("Coach: Werkzeugschleife")
    let today = snapshot.today
    let looked = await run([sse(toolCall("get_sleep_night", "{\"date\":\"\(today)\"}")), sse(answer("Gut geschlafen"))])
    check(looked.1 == nil && looked.0.answer == "Gut geschlafen", "Antwort nach dem Nachschlagen")
    if case .tool(_, let label, let state)? = looked.0.parts.first {
        check(state == .done && label.hasPrefix("Looking at your sleep"), "Schritt sichtbar: \(label)")
    } else { check(false, "Schritt sichtbar") }
    let second = JSONValue.parse(StubProtocol.seen.last?.body ?? "")?["input"]?.arrayValue ?? []
    check(second.count == 4 && second[1]["encrypted_content"] == "enc" && second[2]["type"] == "function_call", "Reasoning und Aufruf in Originalreihenfolge zurück")
    check(second.count == 4 && second[2].objectValue?["caller"] == nil, "null-Felder entfernt")
    check(second.last?["type"] == "function_call_output" && second.last?["call_id"] == "call_1" && second.last?["output"]?.stringValue?.contains("minutes_asleep") == true, "Ergebnis mit call_id")

    let corrected = await run([sse(toolCall("get_sleep_night", "{\"date\":\"gestern\"}")), sse(answer("Ok, fertig"))])
    let failure = JSONValue.parse(StubProtocol.seen.last?.body ?? "")?["input"]?.arrayValue?.last?["output"]?.stringValue ?? ""
    check(corrected.1 == nil && failure.contains("YYYY-MM-DD"), "Falsche Argumente gehen als Fehler ans Modell zurück")
    if case .tool(_, _, let state)? = corrected.0.parts.first { check(state == .failed, "Schritt als fehlgeschlagen markiert") }

    let endless = (0...CoachAgent.maxToolRounds).map { sse(toolCall("get_profile", "{}", id: "c\($0)")) }
    let limited = await run(endless + [sse(answer("nie"))])
    check(limited.1 == .toolLimit && StubProtocol.unused == 1, "Endlosschleife endet nach \(CoachAgent.maxToolRounds) Runden")
    check(JSONValue.parse(StubProtocol.seen.last?.body ?? "")?["tool_choice"] == "none", "Letzte Runde verbietet Werkzeuge")
    let rescued = await run(Array(endless.dropLast()) + [sse(answer("Fertig."))])
    check(rescued.1 == nil && rescued.0.answer == "Fertig.", "… und darf noch antworten")

    section("Coach: Fehler im Ablauf")
    let failed: [JSONValue] = [
        ["type": "response.output_text.delta", "delta": "Teil"],
        ["type": "response.failed", "response": ["error": ["code": "subscription_sharing_usage_limit_exceeded", "message": "x"]]],
    ]
    let limit = await run([sse(failed)])
    check(limit.1 == .usageLimit && limit.0.answer == "Teil", "Limit mitten im Strom, Teiltext bleibt")
    check(await run([sse(Array(answer("Halb").dropLast()))]).1 == .interrupted, "Ohne response.completed kein Erfolg")
    check(await run([sse([["type": "response.incomplete", "response": ["incomplete_details": ["reason": "content_filter"]]]])]).1 == .blocked, "content_filter")
    check(await run([sse([["type": "error", "code": "rate_limit_exceeded", "message": "x"]])]).1 == .rateLimited, "error-Ereignis")
    let renewed = await run([json(["detail": "x"], status: 401), sse(answer("Wieder da"))])
    check(renewed.1 == nil && StubProtocol.seen.map(\.authorization) == ["Bearer t1", "Bearer t2"] && rejections.load("token") == Data("t1".utf8), "401 erneuert den Token genau einmal")
    check(await run([json(["detail": "x"], status: 401), json(["detail": "x"], status: 401)]).1 == .sessionExpired, "Zweites 401 meldet abgelaufene Sitzung")
    check(await run([json(["error": ["code": "invalid_api_key"]], status: 401)], provider: .apiKey).1 == .invalidAPIKey && StubProtocol.seen.count == 1, "API-Schlüssel: 401 ohne Wiederholung")
    check(await run([.init(status: 503), .init(status: 503), sse(answer("Da bin ich"))]).1 == nil, "503 wird wiederholt")
    check(await run([.init(status: 503), .init(status: 503), .init(status: 503)]).1 == .server("HTTP 503"), "… aber höchstens zweimal")
    check(await run([json(["error": ["code": "subscription_sharing_usage_limit_exceeded"]], status: 429)]).1 == .usageLimit && StubProtocol.seen.count == 1, "Limit wird nicht wiederholt")
    check(await run([.init(error: URLError(.notConnectedToInternet))]).1 == .offline, "Offline")
    let redirected = await run([.init(status: 302, headers: ["Location": "https://evil.example/"])])
    check(redirected.1 != nil && StubProtocol.seen.allSatisfy { $0.url.hasPrefix("https://api.openai.com/") }, "Token folgt keiner Weiterleitung")
}

// MARK: - Fehler und Ablage

private func errorTests() {
    section("Coach: Fehlerzuordnung")
    func map(_ status: Int, _ body: JSONValue?, plan: Bool = true) -> CoachError {
        CoachError.from(status: status, body: body, requestID: "req_1", usesPlan: plan)
    }
    check(map(403, ["error": ["code": "subscription_sharing_user_not_eligible"]]) == .notEligible, "Nicht berechtigt")
    check(map(503, ["error": ["code": "subscription_sharing_usage_unavailable"]]) == .usageUnavailable, "Kontingent nicht prüfbar")
    check(map(400, ["error": ["code": "subscription_sharing_unsupported_capability", "param": "tools"]]) == .unsupported("tools"), "Nicht unterstützt, mit param")
    check(map(403, ["detail": "Region"]) == .forbidden("HTTP 403, Region, req_1"), "Antwort nur mit detail")
    check(map(401, nil) == .sessionExpired && map(401, nil, plan: false) == .invalidAPIKey, "401 je nach Zugang")
    check(map(429, ["error": ["type": "insufficient_quota"]], plan: false) == .quotaExhausted, "Guthaben leer")
    check(map(400, ["error": ["code": "context_length_exceeded"]]) == .conversationTooLong, "Zu lang")
    check(!map(500, ["error": ["message": "Key sk-proj-abc123DEF and eyJhbGci.x.y"]]).message(.en).contains("abc123"), "Schlüssel werden geschwärzt")
    check(CoachError.usageLimit.action == .manageUsage && CoachError.planNotEnabled.action == .enablePlan, "Passende Aktion")
}

private func chatTests() {
    section("Coach: Ablage und Markdown")
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-chat-\(UUID().uuidString)")
    let store = ChatStore(directory: root)
    var chat = CoachConversation(isDemo: true, date: Date(timeIntervalSince1970: 1000))
    chat.append(CoachMessage(user: "Wie war\nmeine Woche?", date: Date(timeIntervalSince1970: 1001)))
    var reply = CoachMessage(answerAt: Date(timeIntervalSince1970: 1002))
    [.textStarted(phase: "commentary"), .textDelta("Moment"), .toolStarted(id: "1", label: "Schlaf"), .toolFinished(id: "1", failed: false),
     .textStarted(phase: "final_answer"), .textDelta("Gut."), .toolStarted(id: "2", label: "Puls")].forEach { reply.apply($0) }
    check(reply.answer == "Moment\n\nGut.", "Abgebrochen beim Nachschlagen: Text davor zählt")
    chat.append(reply)
    check(store.save(chat) && store.load().first?.title == "Wie war meine Woche?", "Speichern, Titel aus der ersten Frage")
    let loaded = store.load().first?.messages.last
    check(loaded?.state == .stopped && loaded?.parts.last == .tool(id: "2", label: "Puls", state: .failed), "Unterbrochene Antwort wird beim Laden beendet")
    reply.finish(.failed, error: .usageLimit)
    chat.messages[1] = reply
    store.save(chat)
    check(store.load().first?.messages.last?.error == .usageLimit && chat.turns.count == 1, "Fehler bleibt sichtbar, geht aber nicht ans Modell")
    store.wipe()
    check(store.load().isEmpty && !FileManager.default.fileExists(atPath: store.directory.path), "Löschen entfernt alles")
    try? FileManager.default.removeItem(at: root)

    let blocks = ChatMarkdown.blocks("""
    ## Woche
    Text **fett**
    weiter
    - eins
      - zwei
    2. drei
    | Tag | HRV |
    |---|---:|
    | Mo | 60 |
    | Di |
    ```
    code
    ```
    """)
    check(blocks == [
        .heading("Woche"), .paragraph("Text **fett**\nweiter"), .item(marker: "•", level: 0, text: "eins"),
        .item(marker: "•", level: 1, text: "zwei"), .item(marker: "2.", level: 0, text: "drei"),
        .table(header: ["Tag", "HRV"], rows: [["Mo", "60"], ["Di", ""]]), .code("code"),
    ], "Markdown-Blöcke")
    check(ChatMarkdown.blocks("| Tag |").count == 1 && ChatMarkdown.blocks("```\noffen") == [.code("offen")], "Halbfertige Blöcke stürzen nicht ab")
    check(String(ChatMarkdown.inline("**off").characters) == "off", "Offenes Fett wird geschlossen")
    let link = ChatMarkdown.inline("[Seite](https://example.com)")
    check(String(link.characters) == "Seite" && link.runs.allSatisfy { $0.link == nil }, "Links ohne Ziel")
}
