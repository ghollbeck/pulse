import Foundation

/// Frage oder Antwort aus dem bisherigen Verlauf.
public struct CoachTurn: Sendable, Equatable {
    public let isUser: Bool
    public let text: String
    /// Kennzeichnung des Modells (`final_answer`), wird unverändert zurückgegeben.
    public let phase: String?

    public init(isUser: Bool, text: String, phase: String? = nil) {
        self.isUser = isUser
        self.text = text
        self.phase = phase
    }
}

public enum CoachEvent: Sendable, Equatable {
    /// Ein neuer Textabschnitt beginnt.
    case textStarted(phase: String?)
    case textDelta(String)
    case toolStarted(id: String, label: String)
    case toolFinished(id: String, failed: Bool)
}

/// Fragt das Modell, führt die gewünschten Werkzeuge auf dem Gerät aus und
/// schickt die Ergebnisse zurück, bis eine Antwort steht.
public struct CoachAgent: Sendable {
    /// Danach muss das Modell mit dem antworten, was es hat.
    public static let maxToolRounds = 8
    static let maxCallsPerRound = 12

    let client: ResponsesClient
    let registry: CoachToolRegistry

    public init(client: ResponsesClient, registry: CoachToolRegistry = .standard) {
        self.client = client
        self.registry = registry
    }

    public func run(turns: [CoachTurn], snapshot: CoachSnapshot, model: String) -> AsyncThrowingStream<CoachEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await loop(turns, snapshot, model) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func loop(_ turns: [CoachTurn], _ snapshot: CoachSnapshot, _ model: String, emit: (CoachEvent) -> Void) async throws {
        let instructions = CoachContext.instructions(snapshot, registry: registry)
        var input = Self.input(from: turns)
        for round in 0...Self.maxToolRounds {
            let items = try await respond(ResponsesClient.body(
                model: model, instructions: instructions, input: input,
                tools: registry.definitions, allowTools: round < Self.maxToolRounds
            ), emit: emit)
            let calls = items.filter { $0["type"]?.stringValue == "function_call" }
            guard !calls.isEmpty else {
                guard items.contains(where: { $0["type"]?.stringValue == "message" }) else { throw CoachError.interrupted }
                return
            }
            guard round < Self.maxToolRounds else { break }
            // Ohne `store` muss alles zurück, auch die verschlüsselten Reasoning-Items.
            input += items.map(Self.replayable)
            for (index, call) in calls.enumerated() {
                try Task.checkCancellation()
                input.append(await execute(call, skip: index >= Self.maxCallsPerRound, snapshot, emit: emit))
            }
        }
        throw CoachError.toolLimit
    }

    private func execute(_ call: JSONValue, skip: Bool, _ snapshot: CoachSnapshot, emit: (CoachEvent) -> Void) async -> JSONValue {
        let id = call["call_id"]?.stringValue ?? ""
        let name = call["name"]?.stringValue ?? "", namespace = call["namespace"]?.stringValue
        let arguments = call["arguments"]?.stringValue ?? ""
        var output = JSONValue.object(["error": "Too many calls at once. Combine them."]).text
        if !skip {
            let label = registry.tool(named: name, namespace: namespace)?
                .activity((try? CoachArguments(json: arguments)) ?? CoachArguments([:]), snapshot.language)
            if let label { emit(.toolStarted(id: id, label: label)) }
            let result = await registry.run(name: name, namespace: namespace, arguments: arguments, snapshot: snapshot)
            output = result.output
            if label != nil { emit(.toolFinished(id: id, failed: result.failed)) }
        }
        return ["type": "function_call_output", "call_id": .string(id), "output": .string(output)]
    }

    /// Eine Runde: Text weiterreichen, fertige Items einsammeln. Nur
    /// `response.completed` zählt als Erfolg.
    private func respond(_ body: JSONValue, emit: (CoachEvent) -> Void) async throws -> [JSONValue] {
        var items: [(index: Double, item: JSONValue)] = []
        for try await event in client.stream(body) {
            switch event["type"]?.stringValue {
            case "response.output_item.added":
                if event["item"]?["type"]?.stringValue == "message" {
                    emit(.textStarted(phase: event["item"]?["phase"]?.stringValue))
                }
            case "response.output_text.delta", "response.refusal.delta":
                if let delta = event["delta"]?.stringValue { emit(.textDelta(delta)) }
            case "response.output_item.done":
                if let item = event["item"] { items.append((event["output_index"]?.doubleValue ?? Double(items.count), item)) }
            case "response.completed":
                if items.isEmpty { return event["response"]?["output"]?.arrayValue ?? [] }
                return items.sorted { $0.index < $1.index }.map(\.item)
            case "response.failed":
                throw Self.failure(event["response"]?["error"])
            case "response.incomplete":
                let reason = event["response"]?["incomplete_details"]?["reason"]?.stringValue
                throw reason == "content_filter" ? CoachError.blocked : .interrupted
            case "error":
                throw Self.failure(event["error"] ?? event)
            default: break
            }
        }
        try Task.checkCancellation()
        throw CoachError.interrupted
    }

    private static func failure(_ error: JSONValue?) -> CoachError {
        let code = error?["code"]?.stringValue
        return code.flatMap { CoachError.from(code: $0, param: error?["param"]?.stringValue) }
            ?? .server(CoachError.redacted(code ?? ""))
    }

    /// Felder mit `null` stehen nur in Ausgaben und werden als Eingabe abgelehnt.
    static func replayable(_ item: JSONValue) -> JSONValue {
        guard let fields = item.objectValue else { return item }
        return .object(fields.filter { $0.value != .null })
    }

    /// Verlauf als Eingabe. Alte Werkzeug-Ergebnisse bleiben weg: die Daten
    /// liegen auf dem Gerät und können sich seitdem geändert haben.
    static func input(from turns: [CoachTurn], maxCharacters: Int = 60_000) -> [JSONValue] {
        var kept: [CoachTurn] = []
        var budget = maxCharacters
        for turn in turns.reversed() where !turn.text.isEmpty {
            budget -= turn.text.count
            if budget < 0, !kept.isEmpty { break }
            kept.insert(turn, at: 0)
        }
        return kept.map { turn in
            var item: [String: JSONValue] = [
                "role": turn.isUser ? "user" : "assistant",
                "content": .string(turn.text),
            ]
            if !turn.isUser, let phase = turn.phase { item["phase"] = .string(phase) }
            return .object(item)
        }
    }
}
