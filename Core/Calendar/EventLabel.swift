import Foundation

/// Art eines Termins, am Titel erkannt. Bewusst nur die, bei denen man gern
/// wüsste, was der Körper gemacht hat.
public enum EventKind: CaseIterable, Sendable {
    case interview, exam, presentation, medical, travel, call

    public func label(_ language: PulseLanguage) -> String {
        let de = language == .de
        switch self {
        case .interview: return "Interview"
        case .exam: return de ? "Prüfung" : "Exam"
        case .presentation: return de ? "Präsentation" : "Presentation"
        case .medical: return de ? "Arzt" : "Doctor"
        case .travel: return de ? "Reise" : "Travel"
        case .call: return de ? "Anruf" : "Call"
        }
    }

    var weight: Int {
        switch self {
        case .interview, .exam, .presentation: return 30
        case .medical, .travel: return 20
        case .call: return 8
        }
    }

    /// Wortteile, die auch in zusammengesetzten Wörtern eindeutig sind.
    private var stems: [String] {
        switch self {
        case .interview: return ["interview", "vorstellungsgesprach", "bewerbungsgesprach"]
        case .exam: return ["prufung", "klausur", "midterm"]
        case .presentation: return ["presentation", "prasentation", "keynote", "vortrag", "referat"]
        case .medical: return ["zahnarzt", "hausarzt", "arzttermin", "doctor", "dentist", "therapie", "therapy", "physio"]
        case .travel: return ["flight", "abflug", "airport", "flughafen"]
        case .call: return ["telefonat", "telefontermin", "videocall"]
        }
    }

    /// Kurze Wörter zählen nur allein: „Talk", aber nicht „Stalker".
    private var words: Set<String> {
        switch self {
        case .interview: return []
        case .exam: return ["exam", "exams", "finals"]
        case .presentation: return ["pitch", "talk", "demo", "speech", "defense", "defence", "rede"]
        case .medical: return ["arzt", "arztin", "dr", "doc"]
        case .travel: return ["flug", "zug", "train"]
        case .call: return ["call", "anruf", "telko"]
        }
    }

    public static func detect(_ title: String) -> EventKind? {
        let plain = EventLabel.plain(title)
        let words = Set(plain.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        return allCases.first { kind in
            kind.stems.contains { plain.contains($0) } || !kind.words.isDisjoint(with: words)
        }
    }
}

/// Kurzer Name und Gewicht eines Termins für die Zeile über den Diagrammen.
public struct EventLabel: Equatable, Sendable {
    public let text: String
    /// Größer ist wichtiger. Ab `notable` auch in der Monatsansicht.
    public let importance: Int

    public static let notable = 15

    /// `repeats`: wie oft ein Termin mit diesem Titel vorkommt. Nil ohne Titel,
    /// denn „Ohne Titel" sagt nichts.
    public init?(title: String, level: EventImpact.Level?, repeats: Int, language: PulseLanguage) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let kind = EventKind.detect(title)
        text = kind?.label(language) ?? Self.short(title)
        var score = kind?.weight ?? 0
        switch level {
        case .high: score += 15
        case .raised: score += 6
        case .calm, nil: break
        }
        // Was jede Woche mehrmals im Kalender steht, ist Routine.
        if repeats <= 2 { score += 3 } else if repeats >= 8 { score -= 10 }
        importance = score
    }

    public static func plain(_ title: String) -> String {
        title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Kürzt an einer Wortgrenze, sofern genug übrig bleibt.
    static func short(_ title: String, limit: Int = 18) -> String {
        guard title.count > limit else { return title }
        let cut = title.prefix(limit - 1)
        let whole = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return (whole.count >= 6 ? whole : cut).trimmingCharacters(in: .whitespaces.union(.punctuationCharacters)) + "…"
    }
}

/// Wählt wenige Termine aus und setzt ihre Namen nebeneinander.
public struct EventLabelLayout<ID: Hashable & Sendable>: Sendable {
    public struct Item: Sendable {
        public let id: ID
        /// Mitte des Termins in Sekunden seit Referenzdatum
        public let x: Double
        public let width: Double
        public let importance: Int

        public init(id: ID, x: Double, width: Double, importance: Int) {
            self.id = id
            self.x = x
            self.width = width
            self.importance = importance
        }
    }

    public struct Placed: Equatable, Sendable {
        public let id: ID
        /// Stelle des Termins und linke Kante seines Namens
        public let anchor: Double
        public let left: Double
        public let width: Double
    }

    public let placed: [Placed]

    /// `items` nach Gewicht absteigend sortiert, damit beim Schieben dieselben
    /// Termine stehen bleiben.
    public init(_ items: [Item], window: ChartWindow, width: Double, limit: Int = 3) {
        var result: [Placed] = []
        // Je weiter draußen, desto wichtiger muss ein Termin sein.
        let least = window.span > 10 * ChartMath.day ? EventLabel.notable : (window.span > 2 * ChartMath.day ? 1 : Int.min)
        for item in items {
            guard item.importance >= least, result.count < limit else { break }
            guard item.x >= window.start, item.x <= window.end, item.width <= width else { continue }
            let anchor = (item.x - window.start) / window.span * width
            let left = Stats.clamp(anchor - item.width / 2, 0, width - item.width)
            let isFree = result.allSatisfy { left + item.width + 6 <= $0.left || $0.left + $0.width + 6 <= left }
            if isFree { result.append(Placed(id: item.id, anchor: anchor, left: left, width: item.width)) }
        }
        placed = result
    }
}
