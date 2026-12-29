import Foundation

/// Frage oder Antwort aus dem bisherigen Verlauf.
public struct CoachTurn: Sendable, Equatable {
    public let isUser: Bool
    public let text: String
    /// Kennzeichnung des Modells (`final_answer`), wird unverändert zurückgegeben.
    public let phase: String?
    /// Kurzfassung der Karten, die zu dieser Antwort gezeigt wurden.
    public let cards: [String]

    public init(isUser: Bool, text: String, phase: String? = nil, cards: [String] = []) {
        self.isUser = isUser
        self.text = text
        self.phase = phase
        self.cards = cards
    }
}

public enum CoachEvent: Sendable, Equatable {
    /// Ein neuer Textabschnitt beginnt.
    case textStarted(phase: String?)
    case textDelta(String)
    case toolStarted(id: String, label: String)
    case toolFinished(id: String, failed: Bool)
    case card(CoachCard)
    /// Eine Nachricht, die während der Arbeit kam, ist jetzt beim Modell.
    case steered(String)
}

/// Nachrichten, die der Nutzer schickt, während der Coach noch arbeitet.
public final class CoachSteering: @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [String] = []
    private var isClosed = false

    public init() {}

    /// `false`, wenn die Antwort schon fertig ist und eine neue Frage nötig wird.
    public func add(_ text: String) -> Bool {
        lock.withLock {
            guard !isClosed else { return false }
            queue.append(text)
            return true
        }
    }

    func next() -> String? { lock.withLock { queue.isEmpty ? nil : queue.removeFirst() } }

    /// Nächste Nachricht oder, wenn keine wartet, endgültig Schluss.
    func nextOrClose() -> String? {
        lock.withLock {
            if queue.isEmpty { isClosed = true; return nil }
            return queue.removeFirst()
        }
    }

    /// Was beim Abbruch noch wartete.
    public func drain() -> [String] {
        lock.withLock {
            isClosed = true
            defer { queue = [] }
            return queue
        }
    }
}

/// Fragt das Modell, führt die gewünschten Werkzeuge auf dem Gerät aus und
/// schickt die Ergebnisse zurück, bis eine Antwort steht.
///
/// Der Ablauf folgt dem Kern von Pi (pi-agent-core, MIT): Lesende Werkzeuge
/// einer Runde laufen gleichzeitig, schreibende einzeln; Ergebnisse gehen in
/// der Reihenfolge des Modells zurück; neue Nachrichten des Nutzers werden
/// zwischen zwei Runden eingereiht. Pi selbst braucht Node.js und läuft nicht
/// in einer iPhone-App, deshalb ist das hier eine eigene Umsetzung in Swift.
public struct CoachAgent: Sendable {
    /// Danach muss das Modell mit dem antworten, was es hat.
    public static let maxToolRounds = 14
    static let maxCallsPerRound = 12

    let client: ResponsesClient
    let registry: CoachToolRegistry

    public init(client: ResponsesClient, registry: CoachToolRegistry = .standard) {
        self.client = client
        self.registry = registry
    }

    public func run(
        turns: [CoachTurn], snapshot: CoachSnapshot, model: String,
        style: CoachStyle = .chat, steering: CoachSteering = CoachSteering()
    ) -> AsyncThrowingStream<CoachEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await loop(turns, snapshot, model, style, steering) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func loop(
        _ turns: [CoachTurn], _ snapshot: CoachSnapshot, _ model: String, _ style: CoachStyle, _ steering: CoachSteering,
        emit: @escaping (CoachEvent) -> Void
    ) async throws {
        var instructions = CoachContext.instructions(snapshot, registry: registry, style: style)
        let shown = turns.flatMap(\.cards)
        if !shown.isEmpty {
            instructions += "\n\n# Cards already shown in this chat (oldest first)\n" + shown.suffix(20).map { "- \($0)" }.joined(separator: "\n")
        }
        var input = Self.input(from: turns)
        var round = 0
        while round <= Self.maxToolRounds {
            let items = try await respond(ResponsesClient.body(
                model: model, instructions: instructions, input: input,
                tools: registry.definitions, allowTools: round < Self.maxToolRounds
            ), emit: emit)
            let calls = items.filter { $0["type"]?.stringValue == "function_call" }
            if calls.isEmpty {
                guard items.contains(where: { $0["type"]?.stringValue == "message" }) else { throw CoachError.interrupted }
                guard let text = steering.nextOrClose() else { return }
                input += items.map(Self.replayable)
                steer(text, &input, emit)
                // Eine neue Frage bekommt wieder das volle Kontingent.
                round = 0
                continue
            }
            guard round < Self.maxToolRounds else { break }
            // Ohne `store` muss alles zurück, auch die verschlüsselten Reasoning-Items.
            input += items.map(Self.replayable)
            input += try await execute(calls, snapshot, emit: emit)
            while let text = steering.next() { steer(text, &input, emit) }
            round += 1
        }
        throw CoachError.toolLimit
    }

    private func steer(_ text: String, _ input: inout [JSONValue], _ emit: (CoachEvent) -> Void) {
        emit(.steered(text))
        input.append(["role": "user", "content": .string(text)])
    }

    /// Alle Aufrufe einer Runde. Ergebnisse stehen in der Reihenfolge des Modells.
    private func execute(_ calls: [JSONValue], _ snapshot: CoachSnapshot, emit: (CoachEvent) -> Void) async throws -> [JSONValue] {
        let calls = calls.map(Call.init)
        let allowed = Array(calls.prefix(Self.maxCallsPerRound))
        var outputs = Dictionary(uniqueKeysWithValues: calls.indices.dropFirst(allowed.count).map {
            ($0, JSONValue.object(["error": "Too many calls at once. Combine them."]).text)
        })
        func begin(_ call: Call) -> Bool {
            let label = registry.tool(named: call.name, namespace: call.namespace)?
                .activity((try? CoachArguments(json: call.arguments)) ?? CoachArguments([:]), snapshot.language) ?? ""
            if !label.isEmpty { emit(.toolStarted(id: call.id, label: label)) }
            return !label.isEmpty
        }
        func end(_ index: Int, _ result: CoachToolResult, labelled: Bool) {
            outputs[index] = result.output
            if labelled { emit(.toolFinished(id: allowed[index].id, failed: result.failed)) }
        }
        let registry = registry
        if allowed.contains(where: { registry.tool(named: $0.name, namespace: $0.namespace)?.isSequential == true }) {
            for (index, call) in allowed.enumerated() {
                try Task.checkCancellation()
                let labelled = begin(call)
                let result = await registry.run(name: call.name, namespace: call.namespace, arguments: call.arguments, snapshot: snapshot)
                end(index, result, labelled: labelled)
                if let card = result.card { emit(.card(card)) }
            }
        } else {
            let labelled = allowed.map(begin)
            var cards: [Int: CoachCard] = [:]
            await withTaskGroup(of: (Int, CoachToolResult).self) { group in
                for (index, call) in allowed.enumerated() {
                    group.addTask {
                        (index, await registry.run(name: call.name, namespace: call.namespace, arguments: call.arguments, snapshot: snapshot))
                    }
                }
                for await (index, result) in group {
                    end(index, result, labelled: labelled[index])
                    cards[index] = result.card
                }
            }
            for index in cards.keys.sorted() { emit(.card(cards[index]!)) }
        }
        try Task.checkCancellation()
        return calls.enumerated().map { index, call in
            ["type": "function_call_output", "call_id": .string(call.id), "output": .string(outputs[index] ?? "")]
        }
    }

    private struct Call: Sendable {
        let id: String, name: String, namespace: String?, arguments: String
        init(_ item: JSONValue) {
            id = item["call_id"]?.stringValue ?? ""
            name = item["name"]?.stringValue ?? ""
            namespace = item["namespace"]?.stringValue
            arguments = item["arguments"]?.stringValue ?? ""
        }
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
