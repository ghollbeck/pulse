import Foundation

/// Womit bezahlt wird. Der Nutzer wählt; Pulse wechselt nie von selbst.
public enum CoachProvider: String, Codable, Sendable {
    case chatGPT, apiKey
}

/// Liefert den Bearer-Token für die OpenAI-API.
public struct CoachCredentials: Sendable {
    public let provider: CoachProvider
    /// `rejected`: Token, den der Server gerade abgelehnt hat.
    public let token: @Sendable (_ rejected: String?) async throws -> String

    public init(provider: CoachProvider, token: @escaping @Sendable (String?) async throws -> String) {
        self.provider = provider
        self.token = token
    }

    public static func chatGPT(_ auth: ChatGPTAuth) -> CoachCredentials {
        CoachCredentials(provider: .chatGPT) { try await auth.accessToken(rejected: $0) }
    }

    public static func apiKey(_ key: String?) -> CoachCredentials {
        CoachCredentials(provider: .apiKey) { rejected in
            guard let key, !key.isEmpty else { throw CoachError.notSignedIn }
            guard rejected == nil else { throw CoachError.invalidAPIKey }
            return key
        }
    }
}

public struct CoachModel: Codable, Hashable, Identifiable, Sendable {
    public let slug: String
    public let name: String
    public var id: String { slug }

    public init(slug: String, name: String) {
        self.slug = slug
        self.name = name
    }
}

/// Zugriff auf die öffentliche OpenAI-API (Modelle und Responses).
public struct ResponsesClient: Sendable {
    static let base = URL(string: "https://api.openai.com/v1")!

    let credentials: CoachCredentials
    let session: URLSession
    let pause: @Sendable (TimeInterval) async throws -> Void

    public init(
        credentials: CoachCredentials,
        session: URLSession = .coach,
        pause: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.credentials = credentials
        self.session = session
        self.pause = pause
    }

    // MARK: - Modelle

    public func models() async throws -> [CoachModel] {
        let bytes = try await send(URLRequest(url: Self.base.appendingPathComponent("models")))
        var data = Data()
        do {
            for try await byte in bytes { data.append(byte) }
        } catch {
            throw CoachError.from(error)
        }
        return Self.parseModels(JSONValue.parse(data))
    }

    /// Über den Tarif kommt `models` mit Anzeigenamen in fertiger Reihenfolge,
    /// mit API-Schlüssel die öffentliche Liste `data` mit allem Möglichen.
    static func parseModels(_ body: JSONValue?) -> [CoachModel] {
        if let list = body?["models"]?.arrayValue {
            return list.compactMap { entry in
                guard entry["visibility"]?.stringValue == "list", let slug = entry["slug"]?.stringValue else { return nil }
                return CoachModel(slug: slug, name: entry["display_name"]?.stringValue ?? slug)
            }
        }
        let other = ["audio", "realtime", "image", "tts", "transcribe", "search", "instruct", "embedding", "codex", "live"]
        return (body?["data"]?.arrayValue ?? [])
            .compactMap { entry -> (String, Double)? in
                guard let id = entry["id"]?.stringValue, id.hasPrefix("gpt-"),
                      !other.contains(where: id.contains) else { return nil }
                // Datierte Stände doppeln nur den gleichnamigen Eintrag.
                guard id.range(of: #"-\d{4}(-\d{2}-\d{2})?$"#, options: .regularExpression) == nil else { return nil }
                return (id, entry["created"]?.doubleValue ?? 0)
            }
            .sorted { ($0.1, $1.0) > ($1.1, $0.0) }
            .map { CoachModel(slug: $0.0, name: $0.0) }
    }

    // MARK: - Antwort

    /// Nur Felder, die der Tarif-Zugang erlaubt (siehe „Preview limitations“):
    /// kein previous_response_id, max_output_tokens, temperature, metadata …
    static func body(model: String, instructions: String, input: [JSONValue], tools: JSONValue, allowTools: Bool) -> JSONValue {
        [
            "model": .string(model),
            "instructions": .string(instructions),
            "input": .array(input),
            "tools": tools,
            "tool_choice": allowTools ? "auto" : "none",
            "store": false,
            "stream": true,
        ]
    }

    /// Schickt eine Anfrage und liefert die Ereignisse des Stroms.
    func stream(_ body: JSONValue) -> AsyncThrowingStream<JSONValue, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = URLRequest(url: Self.base.appendingPathComponent("responses"))
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    request.httpBody = body.data
                    var parser = SSEParser()
                    for try await byte in try await send(request) {
                        for event in parser.feed(CollectionOfOne(byte)) {
                            if let value = JSONValue.parse(event) { continuation.yield(value) }
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error is CoachError || Task.isCancelled ? error : CoachError.from(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Setzt den Token, erneuert ihn nach einem 401 einmal und wiederholt bei
    /// 503 höchstens zweimal. Danach gilt der Fehler.
    private func send(_ template: URLRequest) async throws -> URLSession.AsyncBytes {
        var rejected: String?
        var waits = [1.0, 4.0]
        while true {
            let token = try await credentials.token(rejected)
            var request = template
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let bytes: URLSession.AsyncBytes, response: URLResponse
            do {
                (bytes, response) = try await session.bytes(for: request, delegate: NoRedirects.shared)
            } catch {
                if Task.isCancelled { throw CancellationError() }
                throw CoachError.from(error)
            }
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if status == 200 { return bytes }

            var data = Data()
            do {
                for try await byte in bytes {
                    data.append(byte)
                    if data.count >= 65_536 { break }
                }
            } catch { /* Der Status genügt für die Zuordnung. */ }
            if status == 401, rejected == nil, credentials.provider == .chatGPT {
                rejected = token
                continue
            }
            if status == 503, !waits.isEmpty {
                try await pause(waits.removeFirst())
                continue
            }
            throw CoachError.from(
                status: status, body: JSONValue.parse(data),
                requestID: http?.value(forHTTPHeaderField: "x-request-id"),
                usesPlan: credentials.provider == .chatGPT
            )
        }
    }
}
