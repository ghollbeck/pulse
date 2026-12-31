import Foundation

public enum VoiceProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    case openAI, gemini
    public var id: String { rawValue }

    public var name: String { self == .openAI ? "OpenAI GPT-Live" : "Google Gemini Live" }
    public var company: String { self == .openAI ? "OpenAI" : "Google" }
    public var model: String { self == .openAI ? "gpt-live-1.2" : "gemini-live-1" }
    public var voices: [String] {
        self == .openAI ? ["marin", "willow", "pearl", "vesper", "stone", "meridian"] : ["Zephyr", "Kore"]
    }
    /// Abtastrate, mit der das Mikrofon gesendet wird. Ausgabe ist immer 24 kHz.
    public var inputRate: Double { self == .openAI ? 24_000 : 16_000 }
    public static let outputRate = 24_000.0
}

public struct VoiceToolCall: Hashable, Sendable {
    public let id: String
    public let name: String
    public let arguments: String
    public init(id: String, name: String, arguments: String) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

public enum VoiceEvent: Equatable, Sendable {
    case ready
    /// PCM, 16 Bit, mono, 24 kHz.
    case audio(Data)
    case userText(String)
    case assistantText(String)
    /// Der Nutzer redet dazwischen: Wiedergabe sofort verwerfen.
    case interrupted
    case turnComplete
    case toolCalls([VoiceToolCall])
    case toolsCancelled([String])
    /// GPT-Live gibt eine Aufgabe an den Coach ab; den Wortlaut kennt nur der
    /// Mitschnitt.
    case delegated(id: String)
    case endingSoon
    case closed(reason: String)
    case failed(VoiceError)
}

public enum VoiceError: Error, Hashable, Sendable {
    case noKey, invalidKey, noCredit, modelUnavailable, rateLimited, microphoneDenied, audio, offline, disconnected
    case server(String)

    public func message(_ language: PulseLanguage, _ provider: VoiceProvider) -> String {
        let de = language == .de
        switch self {
        case .noKey: return de ? "Hinterlege zuerst einen API-Schlüssel für \(provider.company)." : "Add an API key for \(provider.company) first."
        case .invalidKey: return de ? "\(provider.company) hat den API-Schlüssel nicht akzeptiert." : "\(provider.company) did not accept the API key."
        case .noCredit: return de ? "Das Guthaben oder Kontingent bei \(provider.company) ist aufgebraucht." : "Your credit or quota at \(provider.company) is used up."
        case .modelUnavailable: return de ? "Dein Schlüssel hat keinen Zugriff auf \(provider.model)." : "Your key has no access to \(provider.model)."
        case .rateLimited: return de ? "Zu viele Anfragen in kurzer Zeit. Warte einen Moment." : "Too many requests in a short time. Wait a moment."
        case .microphoneDenied: return de ? "Pulse darf das Mikrofon nicht nutzen. Erlaube es in den iOS-Einstellungen." : "Pulse may not use the microphone. Allow it in iOS Settings."
        case .audio: return de ? "Mikrofon oder Lautsprecher lassen sich gerade nicht nutzen." : "The microphone or speaker cannot be used right now."
        case .offline: return de ? "Keine Internetverbindung." : "No internet connection."
        case .disconnected: return de ? "Die Verbindung wurde getrennt." : "The connection was lost."
        case .server(let detail): return (de ? "\(provider.company) meldet einen Fehler" : "\(provider.company) reported an error") + (detail.isEmpty ? "." : ": \(detail)")
        }
    }

    /// Ordnet Fehlercode oder Schließgrund zu.
    static func from(code: String, message: String) -> VoiceError {
        let text = (code + " " + message).lowercased()
        func has(_ parts: String...) -> Bool { parts.contains(where: text.contains) }
        if has("invalid_api_key", "api key not valid", "api_key_invalid", "incorrect api key", "unauthenticated", "unregistered callers") { return .invalidKey }
        if has("insufficient_quota", "billing", "resource_exhausted", "quota", "credit") { return .noCredit }
        if has("model_not_found", "not found for api version", "does not have access to model") { return .modelUnavailable }
        if has("rate_limit") { return .rateLimited }
        return .server(String(CoachError.redacted(message.isEmpty ? code : message).prefix(160)))
    }

    public static func from(status: Int, body: JSONValue?) -> VoiceError {
        let error = body?["error"]
        let known = from(code: error?["code"]?.stringValue ?? error?["status"]?.stringValue ?? "", message: error?["message"]?.stringValue ?? "")
        if case .server = known {
            switch status {
            case 401, 403: return .invalidKey
            case 404: return .modelUnavailable
            case 429: return .rateLimited
            default: return .server("HTTP \(status)")
            }
        }
        return known
    }
}

/// Übersetzt zwischen der App und dem Protokoll eines Anbieters. Ohne Netz und
/// Ton, damit es sich prüfen lässt.
public protocol VoiceCodec: Sendable {
    var provider: VoiceProvider { get }
    func request(key: String) -> URLRequest
    /// Erste Nachricht nach dem Verbinden.
    func start(instructions: String, voice: String, registry: CoachToolRegistry) -> JSONValue
    func audio(_ pcm: Data) -> JSONValue
    func events(_ message: JSONValue) -> [VoiceEvent]
}

/// OpenAI GPT-Live. Das Sprachmodell führt das Gespräch und gibt alles, was
/// Daten braucht, an den Coach auf dem iPhone ab („client delegation“). Der
/// läuft wie im Chat über die ChatGPT-Anmeldung.
public struct OpenAILiveCodec: VoiceCodec {
    public let provider = VoiceProvider.openAI
    public init() {}

    public func request(key: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "wss://api.openai.com/v1/live/sessions")!)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        return request
    }

    public func start(instructions: String, voice: String, registry: CoachToolRegistry) -> JSONValue {
        [
            "type": "session.start",
            "session": [
                "model": .string(provider.model),
                "instructions": .string(instructions),
                "audio": ["format": ["type": "audio/pcm", "rate": 24_000], "output": ["voice": .string(voice)]],
                "delegation": ["type": "client"],
            ],
        ]
    }

    public func audio(_ pcm: Data) -> JSONValue {
        ["type": "session.input_audio.append", "audio": .string(pcm.base64EncodedString())]
    }

    /// Ergebnis, das GPT-Live in eigenen Worten vorträgt. Höchstens 500 Token.
    public func result(_ text: String, delegation: String) -> JSONValue {
        ["type": "session.commentary.append", "delegation_id": .string(delegation), "content": .string(String(text.prefix(1_400)))]
    }

    public var close: JSONValue { ["type": "session.close"] }

    public func events(_ message: JSONValue) -> [VoiceEvent] {
        switch message["type"]?.stringValue {
        case "session.started": return [.ready]
        case "session.output_audio.delta":
            return message["delta"]?.stringValue.flatMap { Data(base64Encoded: $0) }.map { [.audio($0)] } ?? []
        case "session.input_transcript.delta": return message["delta"]?.stringValue.map { [.userText($0)] } ?? []
        case "session.output_transcript.delta": return message["delta"]?.stringValue.map { [.assistantText($0)] } ?? []
        case "session.delegation.created": return message["delegation"]?["id"]?.stringValue.map { [.delegated(id: $0)] } ?? []
        case "session.closed": return [.closed(reason: message["reason"]?.stringValue ?? "")]
        case "error":
            return [.failed(.from(code: message["error"]?["code"]?.stringValue ?? "", message: message["error"]?["message"]?.stringValue ?? ""))]
        default: return []
        }
    }
}

/// Google Gemini Live. Das Modell ruft die Werkzeuge des Coachs direkt auf.
public struct GeminiLiveCodec: VoiceCodec {
    public let provider = VoiceProvider.gemini
    public init() {}

    /// Google sieht den Schlüssel bei WebSockets nur in der Adresse vor. Die
    /// Adresse darf deshalb nirgends protokolliert werden.
    public func request(key: String) -> URLRequest {
        var parts = URLComponents(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")!
        parts.queryItems = [URLQueryItem(name: "key", value: key)]
        return URLRequest(url: parts.url!)
    }

    public func start(instructions: String, voice: String, registry: CoachToolRegistry) -> JSONValue {
        [
            "setup": [
                "model": .string("models/\(provider.model)"),
                "generationConfig": [
                    "responseModalities": ["AUDIO"],
                    "speechConfig": ["voiceConfig": ["prebuiltVoiceConfig": ["voiceName": .string(voice)]]],
                ],
                "systemInstruction": ["parts": [["text": .string(instructions)]]],
                "tools": [["functionDeclarations": .array(registry.tools.map(Self.declaration))]],
                "inputAudioTranscription": [:],
                "outputAudioTranscription": [:],
                "contextWindowCompression": ["slidingWindow": [:]],
            ],
        ]
    }

    private static func declaration(_ tool: any CoachTool) -> JSONValue {
        var fields: [String: JSONValue] = [
            "name": .string(tool.name), "description": .string(tool.description), "behavior": "BLOCKING",
        ]
        if !tool.parameters.isEmpty { fields["parameters"] = schema(CoachParameter.object(tool.parameters)) }
        return .object(fields)
    }

    /// JSON Schema in Googles Schema: Typen groß, `null` als `nullable`, keine
    /// `additionalProperties`; optionale Felder sind nicht `required`.
    static func schema(_ value: JSONValue) -> JSONValue {
        guard var fields = value.objectValue else { return value }
        fields["additionalProperties"] = nil
        var optional = false
        if let types = fields["type"]?.arrayValue {
            optional = types.contains("null")
            fields["type"] = types.first { $0 != "null" }
        }
        if let type = fields["type"]?.stringValue { fields["type"] = .string(type.uppercased()) }
        if optional { fields["nullable"] = true }
        if let values = fields["enum"]?.arrayValue { fields["enum"] = .array(values.filter { $0 != .null }) }
        if let items = fields["items"] { fields["items"] = schema(items) }
        if let properties = fields["properties"]?.objectValue {
            let converted = properties.mapValues(schema)
            fields["properties"] = .object(converted)
            fields["required"] = .array((fields["required"]?.arrayValue ?? []).filter { name in
                name.stringValue.flatMap { converted[$0]?["nullable"] } != .bool(true)
            })
        }
        return .object(fields)
    }

    public func audio(_ pcm: Data) -> JSONValue {
        ["realtimeInput": ["audio": ["data": .string(pcm.base64EncodedString()), "mimeType": "audio/pcm;rate=16000"]]]
    }

    public var audioPaused: JSONValue { ["realtimeInput": ["audioStreamEnd": true]] }

    public func results(_ results: [(call: VoiceToolCall, output: String)]) -> JSONValue {
        ["toolResponse": ["functionResponses": .array(results.map { call, output in
            ["id": .string(call.id), "name": .string(call.name), "response": ["result": JSONValue.parse(output) ?? .string(output)]]
        })]]
    }

    public func events(_ message: JSONValue) -> [VoiceEvent] {
        var events: [VoiceEvent] = []
        if message["setupComplete"] != nil { events.append(.ready) }
        if let content = message["serverContent"] {
            if let text = content["inputTranscription"]?["text"]?.stringValue { events.append(.userText(text)) }
            if content["interrupted"] == .bool(true) { events.append(.interrupted) }
            if let text = content["outputTranscription"]?["text"]?.stringValue { events.append(.assistantText(text)) }
            for part in content["modelTurn"]?["parts"]?.arrayValue ?? [] {
                if let data = part["inlineData"]?["data"]?.stringValue.flatMap({ Data(base64Encoded: $0) }) { events.append(.audio(data)) }
            }
            if content["turnComplete"] == .bool(true) { events.append(.turnComplete) }
        }
        if let calls = message["toolCall"]?["functionCalls"]?.arrayValue {
            events.append(.toolCalls(calls.map {
                VoiceToolCall(id: $0["id"]?.stringValue ?? "", name: $0["name"]?.stringValue ?? "", arguments: ($0["args"] ?? [:]).text)
            }))
        }
        if let ids = message["toolCallCancellation"]?["ids"]?.arrayValue { events.append(.toolsCancelled(ids.compactMap(\.stringValue))) }
        if message["goAway"] != nil { events.append(.endingSoon) }
        if let error = message["error"] {
            events.append(.failed(.from(code: error["status"]?.stringValue ?? "", message: error["message"]?.stringValue ?? "")))
        }
        return events
    }
}

public enum VoiceKeyCheck {
    /// Prüft einen Schlüssel über die Modellliste und ob das Sprachmodell dabei ist.
    public static func run(_ provider: VoiceProvider, key: String, session: URLSession = .coach) async throws {
        var request: URLRequest
        switch provider {
        case .openAI:
            request = URLRequest(url: URL(string: "https://api.openai.com/v1/models/\(provider.model)")!)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        case .gemini:
            request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(provider.model)")!)
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        }
        request.timeoutInterval = 20
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) } catch { throw VoiceError.offline }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw VoiceError.from(status: status, body: JSONValue.parse(data)) }
    }
}

public enum VoicePrompt {
    /// GPT-Live führt nur das Gespräch; Daten und Eintragen macht der Coach.
    public static func frontend(_ snapshot: CoachSnapshot) -> String {
        """
        You are the voice of the coach inside Pulse, a health and training app. You are in a live conversation with the user. Speak \(snapshot.language == .de ? "German with the informal \"du\"" : "English") unless the user speaks another language. Be warm, direct and brief: one to three short sentences at a time, no lists.

        You have a capable assistant behind you that you delegate to. It reads all of the user's health data, logs workouts and food, calculates progress, checks the weather and shows charts and cards on the screen. Delegate whenever the user
        - reports training they did (exercise, sets, reps, kg, time, distance), so that it is saved,
        - says what they ate or drank, so that it is saved with calories, protein and sugar,
        - asks about their data, training, progress, plans, calendar or the weather,
        - wants to see, correct or delete something.
        Say a few words like "One moment" while it works. Never invent values, and never claim that something was saved or shown before the assistant confirms it. Report its results in your own words. Small talk and questions the status below answers need no delegation.

        You are not a doctor. If the user mentions chest pain, fainting, severe breathlessness, signs of stroke or thoughts of self-harm, tell them first and clearly to get medical help now.

        \(CoachContext.status(snapshot))
        """
    }
}
