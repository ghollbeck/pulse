import Foundation

/// Gruppe von Werkzeugen. Die Nutzung über den ChatGPT-Tarif verlangt, dass
/// Funktionen in Namespaces liegen.
public struct CoachNamespace: Hashable, Sendable {
    public let name: String
    public let description: String

    public init(name: String, description: String) {
        self.name = name
        self.description = description
    }

    public static let health = CoachNamespace(
        name: "health_data",
        description: "Read the user's own health data stored on this phone: daily metrics, sleep, heart rate, HRV, workouts, journal, health monitor, profile."
    )
    public static let analysis = CoachNamespace(
        name: "analysis",
        description: "Compute statistics over the user's daily metrics on the phone: trends, period comparisons, correlations."
    )
}

/// Ein Werkzeug, mit dem der Coach Daten nachschlägt. Weitere Datenquellen
/// (Kalender, andere Uhren) kommen als eigener Typ dazu und werden mit
/// `CoachToolRegistry.adding(_:)` angemeldet; eigene Daten bringt das Werkzeug
/// als gespeicherte Eigenschaft oder Closure mit.
public protocol CoachTool: Sendable {
    var namespace: CoachNamespace { get }
    var name: String { get }
    /// Für das Modell, auf Englisch.
    var description: String { get }
    var parameters: [CoachParameter] { get }
    /// Zeile im Chat, z. B. „Schlaf ansehen, 20.–28. Dez.“
    func activity(_ arguments: CoachArguments, _ language: PulseLanguage) -> String
    /// Wirft `CoachToolError` bei unbrauchbaren Argumenten; das Modell sieht den
    /// Text und kann sich korrigieren.
    func run(_ arguments: CoachArguments, _ snapshot: CoachSnapshot) async throws -> JSONValue
    /// Optionaler Absatz für den ständigen Kontext, auf Englisch.
    func standingContext(_ snapshot: CoachSnapshot) -> String?
}

public extension CoachTool {
    var namespace: CoachNamespace { .health }
    func standingContext(_ snapshot: CoachSnapshot) -> String? { nil }
}

public struct CoachToolError: Error, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
}

public struct CoachParameter: Sendable {
    public enum Kind: Sendable {
        case string, integer
        case oneOf([String])
    }

    public let name: String
    public let kind: Kind
    public let description: String
    public let optional: Bool

    public init(_ name: String, _ kind: Kind, _ description: String, optional: Bool = false) {
        self.name = name
        self.kind = kind
        self.description = description
        self.optional = optional
    }

    public static let startDate = CoachParameter("start_date", .string, "First day, YYYY-MM-DD.")
    public static let endDate = CoachParameter("end_date", .string, "Last day (inclusive), YYYY-MM-DD.")
    public static let date = CoachParameter("date", .string, "Day, YYYY-MM-DD. A night belongs to the day of waking up.")

    /// Strict Mode: jedes Feld ist `required`, Optionales erlaubt `null`.
    var schema: JSONValue {
        var fields: [String: JSONValue] = ["description": .string(description)]
        let type: String
        switch kind {
        case .string: type = "string"
        case .integer: type = "integer"
        case .oneOf(let values):
            type = "string"
            fields["enum"] = .array(values.map(JSONValue.string) + (optional ? [.null] : []))
        }
        fields["type"] = optional ? [.string(type), "null"] : .string(type)
        return .object(fields)
    }
}

public struct CoachArguments: Sendable {
    public let values: [String: JSONValue]

    public init(_ values: [String: JSONValue]) { self.values = values }

    /// Argumente kommen als JSON-Text vom Modell.
    public init(json: String) throws {
        guard let object = JSONValue.parse(json.isEmpty ? "{}" : json)?.objectValue else {
            throw CoachToolError("Arguments must be a JSON object.")
        }
        values = object
    }

    public func string(_ name: String) -> String? { values[name]?.stringValue }

    public func integer(_ name: String, in range: ClosedRange<Int>, default fallback: Int) throws -> Int {
        guard let value = values[name], value != .null else { return fallback }
        guard let number = value.doubleValue, number == number.rounded(),
              number >= Double(range.lowerBound), number <= Double(range.upperBound) else {
            throw CoachToolError("\(name) must be an integer from \(range.lowerBound) to \(range.upperBound).")
        }
        return Int(number)
    }

    public func day(_ name: String) throws -> String {
        guard let text = string(name), let date = DayKey.date(from: text), DayKey.string(from: date) == text else {
            throw CoachToolError("\(name) must be a valid date in the form YYYY-MM-DD.")
        }
        return text
    }

    public func range(_ start: String = "start_date", _ end: String = "end_date", maxDays: Int) throws -> (start: String, end: String) {
        let from = try day(start), to = try day(end)
        guard from <= to else { throw CoachToolError("\(start) must not be after \(end).") }
        guard let days = DayKey.distance(from: from, to: to), days < maxDays else {
            throw CoachToolError("The range is limited to \(maxDays) days. Request a shorter one.")
        }
        return (from, to)
    }

    /// Ortszeit „YYYY-MM-DDTHH:MM“.
    public func time(_ name: String) throws -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        guard let text = string(name), let date = formatter.date(from: String(text.prefix(16))) else {
            throw CoachToolError("\(name) must be local time in the form YYYY-MM-DDTHH:MM.")
        }
        return date
    }

    public func metric(_ name: String) throws -> CoachMetric {
        guard let metric = string(name).flatMap(CoachMetric.init(rawValue:)) else {
            throw CoachToolError("\(name) must be one of: \(CoachMetric.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        return metric
    }
}

public struct CoachToolRegistry: Sendable {
    public private(set) var tools: [any CoachTool]

    public init(_ tools: [any CoachTool]) { self.tools = tools }

    public static let standard = CoachToolRegistry([
        DailySummaryTool(), SleepNightTool(), HeartRateTool(), OvernightHRVTool(), WorkoutsTool(),
        HealthStatusTool(), JournalTool(), ProfileTool(), CalendarEventsTool(),
        TrendTool(), CompareTool(), CorrelationTool(),
    ])

    public func adding(_ tool: any CoachTool) -> CoachToolRegistry {
        CoachToolRegistry(tools + [tool])
    }

    /// Größer darf ein Ergebnis nicht werden, sonst verdrängt es das Gespräch.
    static let maxOutputCharacters = 40_000

    /// `tools` der Anfrage: ein Eintrag je Namespace.
    public var definitions: JSONValue {
        var order: [CoachNamespace] = []
        for tool in tools where !order.contains(tool.namespace) { order.append(tool.namespace) }
        return .array(order.map { namespace in
            [
                "type": "namespace",
                "name": .string(namespace.name),
                "description": .string(namespace.description),
                "tools": .array(tools.filter { $0.namespace == namespace }.map(Self.definition)),
            ]
        })
    }

    private static func definition(_ tool: any CoachTool) -> JSONValue {
        [
            "type": "function",
            "name": .string(tool.name),
            "description": .string(tool.description),
            "strict": true,
            "parameters": [
                "type": "object",
                "properties": .object(Dictionary(uniqueKeysWithValues: tool.parameters.map { ($0.name, $0.schema) })),
                "required": .array(tool.parameters.map { .string($0.name) }),
                "additionalProperties": false,
            ],
        ]
    }

    public func tool(named name: String, namespace: String? = nil) -> (any CoachTool)? {
        tools.first { $0.name == name && (namespace == nil || $0.namespace.name == namespace) }
    }

    /// Führt einen Aufruf aus. Fehler werden zum Ergebnis, damit das Modell
    /// reagieren kann.
    public func run(name: String, namespace: String?, arguments: String, snapshot: CoachSnapshot) async -> (output: String, failed: Bool) {
        func failure(_ message: String) -> (String, Bool) { (JSONValue.object(["error": .string(message)]).text, true) }
        guard let tool = tool(named: name, namespace: namespace) else { return failure("Unknown tool \(name).") }
        do {
            let output = try await tool.run(CoachArguments(json: arguments), snapshot).text
            guard output.count <= Self.maxOutputCharacters else {
                return failure("The result is too large. Request a shorter range.")
            }
            return (output, false)
        } catch let error as CoachToolError {
            return failure(error.message)
        } catch {
            return failure("The data could not be read.")
        }
    }
}
