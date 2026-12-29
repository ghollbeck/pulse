import Foundation

/// Nachricht im Chat. Eine Antwort besteht aus Textabschnitten und den
/// Nachschlage-Schritten dazwischen.
public struct CoachMessage: Codable, Identifiable, Hashable, Sendable {
    public enum State: String, Codable, Sendable {
        case streaming, done, stopped, failed
    }

    public enum Part: Codable, Hashable, Sendable {
        case text(String)
        case tool(id: String, label: String, state: ToolState)
        case card(CoachCard)
    }

    public enum ToolState: String, Codable, Sendable {
        case running, done, failed
    }

    public var id: UUID
    public var isUser: Bool
    public var date: Date
    public var parts: [Part]
    public var state: State
    public var phase: String?
    public var error: CoachError?

    public init(user text: String, date: Date = Date()) {
        id = UUID()
        isUser = true
        self.date = date
        parts = [.text(text)]
        state = .done
    }

    public init(answerAt date: Date = Date()) {
        id = UUID()
        isUser = false
        self.date = date
        parts = []
        state = .streaming
    }

    /// Eigentliche Antwort: der Text nach dem letzten Nachschlagen. Ohne ihn
    /// (abgebrochen) alles, was schon dastand.
    public var answer: String {
        var texts: [String] = []
        for part in parts {
            switch part {
            case .text(let text): texts.append(text)
            case .tool: texts.removeAll()
            case .card: break
            }
        }
        if texts.allSatisfy(\.isEmpty) {
            texts = parts.compactMap { if case .text(let text) = $0 { return text } else { return nil } }
        }
        return texts.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// Was nach dem Nachschlagen stehen bleibt: alle Karten und der Text der
    /// eigentlichen Antwort, in der Reihenfolge, in der sie kamen.
    public var content: [Part] {
        let last = parts.lastIndex { if case .tool = $0 { return true } else { return false } } ?? -1
        let hasAnswer = parts[(last + 1)...].contains { if case .text(let text) = $0 { return !text.isEmpty } else { return false } }
        return parts.enumerated().compactMap { index, part in
            switch part {
            case .tool: return nil
            case .card: return part
            case .text(let text): return text.isEmpty || (hasAnswer && index < last) ? nil : part
            }
        }
    }

    public var cards: [CoachCard] {
        parts.compactMap { if case .card(let card) = $0 { return card } else { return nil } }
    }

    public mutating func apply(_ event: CoachEvent) {
        switch event {
        case .textStarted(let phase):
            self.phase = phase
            parts.append(.text(""))
        case .textDelta(let delta):
            if case .text(let text)? = parts.last {
                parts[parts.count - 1] = .text(text + delta)
            } else {
                parts.append(.text(delta))
            }
        case .toolStarted(let id, let label):
            parts.append(.tool(id: id, label: label, state: .running))
        case .card(let card):
            parts.append(.card(card))
        case .steered: break // Der Chat beginnt dafür eine neue Nachricht.
        case .toolFinished(let id, let failed):
            for (index, part) in parts.enumerated() {
                if case .tool(id, let label, _) = part {
                    parts[index] = .tool(id: id, label: label, state: failed ? .failed : .done)
                }
            }
        }
    }

    /// Schließt eine laufende Antwort ab, auch nach einem Absturz.
    public mutating func finish(_ state: State, error: CoachError? = nil) {
        self.state = state
        self.error = error
        parts = parts.compactMap { part in
            if case .tool(let id, let label, .running) = part { return .tool(id: id, label: label, state: .failed) }
            if case .text(let text) = part, text.isEmpty { return nil }
            return part
        }
    }

    /// Zeile aus einem Gespräch per Stimme.
    public init(spoken text: String, isUser: Bool, date: Date = Date()) {
        self.init(user: text, date: date)
        self.isUser = isUser
    }
}

public struct CoachConversation: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    public var createdAt: Date
    public var updatedAt: Date
    /// Mit Demo-Daten geführt; wird nicht mit echten fortgesetzt.
    public var isDemo: Bool
    public var messages: [CoachMessage]

    public init(isDemo: Bool, date: Date = Date()) {
        id = UUID()
        title = ""
        createdAt = date
        updatedAt = date
        self.isDemo = isDemo
        messages = []
    }

    public mutating func append(_ message: CoachMessage) {
        if title.isEmpty, message.isUser {
            let line = message.answer.replacingOccurrences(of: "\n", with: " ")
            title = line.count > 60 ? line.prefix(59).trimmingCharacters(in: .whitespaces) + "…" : line
        }
        messages.append(message)
        updatedAt = message.date
    }

    /// Verlauf für das Modell, ohne leere und fehlgeschlagene Antworten.
    public var turns: [CoachTurn] {
        messages.filter { $0.isUser || ($0.state != .failed && $0.state != .streaming) }.map {
            CoachTurn(isUser: $0.isUser, text: $0.answer, phase: $0.phase, cards: $0.cards.map(\.summary))
        }
    }
}

/// Speichert jede Unterhaltung als eigene Datei, nur auf diesem Gerät und bei
/// gesperrtem iPhone verschlüsselt.
public struct ChatStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory.appendingPathComponent("Chats", isDirectory: true)
    }

    private func url(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".json") }

    public func load() -> [CoachConversation] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(CoachConversation.self, from: Data(contentsOf: $0)) }
            .map { conversation in
                var conversation = conversation
                for index in conversation.messages.indices where conversation.messages[index].state == .streaming {
                    conversation.messages[index].finish(.stopped)
                }
                return conversation
            }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    @discardableResult
    public func save(_ conversation: CoachConversation) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var options: Data.WritingOptions = [.atomic]
            #if os(iOS)
            // Eine Antwort kann noch eintreffen, wenn das iPhone schon gesperrt ist.
            options.insert(.completeFileProtectionUnlessOpen)
            #endif
            try encoder.encode(conversation).write(to: url(conversation.id), options: options)
            return true
        } catch {
            return false
        }
    }

    public func delete(_ id: UUID) { try? FileManager.default.removeItem(at: url(id)) }

    public func wipe() { try? FileManager.default.removeItem(at: directory) }
}
