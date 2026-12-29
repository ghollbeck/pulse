import Foundation

/// Zerlegt einen Server-Sent-Events-Strom. Arbeitet auf Bytes, damit Zeilen,
/// CRLF und Umlaute auch über Paketgrenzen hinweg heil bleiben.
public struct SSEParser: Sendable {
    private var line: [UInt8] = []
    private var dataLines: [String] = []
    private var lastWasCR = false

    public init() {}

    /// Nimmt das nächste Stück und liefert die `data`-Inhalte fertiger Ereignisse.
    public mutating func feed<Bytes: Sequence>(_ bytes: Bytes) -> [String] where Bytes.Element == UInt8 {
        var events: [String] = []
        for byte in bytes {
            if byte == 0x0A, lastWasCR {
                lastWasCR = false // zweite Hälfte von CRLF
                continue
            }
            lastWasCR = byte == 0x0D
            if byte == 0x0A || byte == 0x0D {
                if let event = endLine() { events.append(event) }
            } else {
                line.append(byte)
            }
        }
        return events
    }

    private mutating func endLine() -> String? {
        defer { line.removeAll(keepingCapacity: true) }
        if line.isEmpty {
            guard !dataLines.isEmpty else { return nil }
            defer { dataLines.removeAll() }
            return dataLines.joined(separator: "\n")
        }
        let text = String(decoding: line, as: UTF8.self)
        guard text.hasPrefix("data:") else { return nil } // event:, id:, Kommentare
        let value = text.dropFirst(5)
        dataLines.append(String(value.first == " " ? value.dropFirst() : value))
        return nil
    }
}
