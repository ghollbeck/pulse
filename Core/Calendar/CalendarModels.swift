import Foundation

/// Ein Kalendertermin. Bewusst sparsam: keine Beschreibung, keine Teilnehmer.
public struct CalendarEvent: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var calendarID: String
    public var title: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool

    public init(id: String, calendarID: String, title: String, start: Date, end: Date, isAllDay: Bool = false) {
        self.id = id
        self.calendarID = calendarID
        self.title = title
        self.start = start
        self.end = max(start, end)
        self.isAllDay = isAllDay
    }

    public var minutes: Double { end.timeIntervalSince(start) / 60 }
}

public struct CalendarInfo: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var isPrimary: Bool

    public init(id: String, name: String, isPrimary: Bool = false) {
        self.id = id
        self.name = name
        self.isPrimary = isPrimary
    }
}

/// Lokaler Speicher der Termine; mit Dateischutz, weil Titel privat sind.
public final class CalendarStore {
    private struct Snapshot: Codable {
        var events: [CalendarEvent]
        var calendars: [CalendarInfo]
        var syncedAt: Date?
    }

    public private(set) var events: [CalendarEvent] = []
    public private(set) var calendars: [CalendarInfo] = []
    public private(set) var syncedAt: Date?
    private let fileURL: URL

    public init(directory: URL, filename: String = "calendar.json") {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent(filename)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: fileURL),
              let stored = try? decoder.decode(Snapshot.self, from: data) else { return }
        events = stored.events
        calendars = stored.calendars
        syncedAt = stored.syncedAt
    }

    public func replace(events: [CalendarEvent], calendars: [CalendarInfo], syncedAt: Date = Date()) {
        self.events = events.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
        self.calendars = calendars
        self.syncedAt = syncedAt
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(Snapshot(events: self.events, calendars: calendars, syncedAt: syncedAt)) else { return }
        #if os(iOS)
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? data.write(to: fileURL, options: .atomic)
        #endif
    }

    public func wipe() {
        events = []
        calendars = []
        syncedAt = nil
        try? FileManager.default.removeItem(at: fileURL)
    }
}

// MARK: - Wirkung eines Termins auf den Puls

/// Puls während eines Termins im Vergleich zum ruhigen Alltag desselben Tages.
public struct EventImpact: Equatable, Sendable {
    public enum Level: Int, Comparable, Sendable {
        case calm, raised, high
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    /// Ø Puls im Termin
    public let mean: Double
    public let peak: Double
    /// Üblicher Puls im Wachen in den Stunden rundherum, ohne Termine und Sport
    public let baseline: Double
    /// Ø Puls in den 15 Minuten davor, falls gemessen
    public let before: Double?
    public let sampleCount: Int

    public var delta: Double { mean - baseline }

    public var level: Level {
        if delta >= 15 { return .high }
        if delta >= 8 { return .raised }
        return .calm
    }
}

public enum EventImpactEngine {
    /// Stunden vor und nach dem Termin, aus denen der Vergleichswert stammt.
    static let surroundingHours = 4.0
    static let minimumSamples = 5
    static let minimumBaselineSamples = 20

    /// nil bei ganztägigen oder sehr langen Terminen, während Sport oder Schlaf
    /// und ohne genug Messwerte. Puls allein kennt keinen Grund: Bewegung,
    /// Kaffee und Aufregung sehen gleich aus.
    public static func impact(
        of event: CalendarEvent,
        days: [String: DayRecord],
        otherEvents: [CalendarEvent] = []
    ) -> EventImpact? {
        guard !event.isAllDay, event.minutes >= 5, event.minutes <= 8 * 60 else { return nil }
        let reach = surroundingHours * 3600
        let window = DateInterval(start: event.start.addingTimeInterval(-reach), end: event.end.addingTimeInterval(reach))
        let records = DayKey.keys(from: DayKey.string(from: window.start), to: DayKey.string(from: window.end))
            .compactMap { days[$0] }
        let own = DateInterval(start: event.start, end: event.end)

        let workouts = records.flatMap(\.workouts).compactMap { interval($0.start, $0.end) }
        let sleeps = records.flatMap(\.sleepSessions).compactMap { interval($0.start, $0.end) }
        guard !workouts.contains(where: { overlaps($0, own) }),
              !sleeps.contains(where: { overlaps($0, own) }) else { return nil }

        // Nach Sport bleibt der Puls noch eine Weile erhöht.
        let excluded = sleeps
            + workouts.map { DateInterval(start: $0.start, end: $0.end.addingTimeInterval(30 * 60)) }
            + otherEvents.filter { $0.id != event.id && !$0.isAllDay && $0.minutes <= 8 * 60 }
                .compactMap { interval($0.start, $0.end) }
                .filter { overlaps($0, window) }

        var inside: [Double] = []
        var lead: [Double] = []
        var around: [Double] = []
        for sample in records.flatMap(\.hrSamples) where sample.bpm.isFinite && sample.bpm > 0 {
            if sample.t >= own.start, sample.t <= own.end {
                inside.append(sample.bpm)
            } else if sample.t >= window.start, sample.t <= window.end {
                if sample.t < own.start, sample.t >= own.start.addingTimeInterval(-15 * 60) { lead.append(sample.bpm) }
                if !excluded.contains(where: { $0.start <= sample.t && sample.t <= $0.end }) { around.append(sample.bpm) }
            }
        }
        guard inside.count >= minimumSamples, around.count >= minimumBaselineSamples,
              let baseline = Stats.percentile(around, 0.5), let peak = inside.max() else { return nil }
        return EventImpact(
            mean: Stats.mean(inside),
            peak: peak,
            baseline: baseline,
            before: lead.count >= 3 ? Stats.mean(lead) : nil,
            sampleCount: inside.count
        )
    }

    /// `DateInterval` bricht bei Ende vor Beginn ab.
    private static func interval(_ start: Date, _ end: Date) -> DateInterval? {
        end >= start ? DateInterval(start: start, end: end) : nil
    }

    /// Nur echte Überschneidung, nicht bloß eine gemeinsame Grenze.
    private static func overlaps(_ a: DateInterval, _ b: DateInterval) -> Bool {
        a.start < b.end && b.start < a.end
    }
}

// MARK: - Demo

public enum DemoCalendar {
    private static let templates: [(weekday: Int, hour: Int, minute: Int, length: Int, title: String, pulse: Double)] = [
        (2, 9, 30, 30, "Team Standup", 2),
        (2, 14, 0, 60, "Investor Pitch", 27),
        (3, 11, 0, 45, "1:1 with Alex", 4),
        (3, 16, 0, 60, "Design Review", 9),
        (4, 9, 30, 30, "Team Standup", 1),
        (4, 13, 0, 90, "Board Presentation", 22),
        (5, 10, 0, 60, "Customer Call", 11),
        (6, 9, 30, 30, "Team Standup", 2),
        (6, 15, 0, 45, "Job Interview", 18),
        (7, 19, 30, 120, "Dinner with Friends", 5),
    ]

    public static let calendar = CalendarInfo(id: "demo", name: "Demo", isPrimary: true)

    public static func events(daysBack: Int, today: Date = Date()) -> [CalendarEvent] {
        let calendar = Calendar.current
        let midnight = calendar.startOfDay(for: today)
        return (0..<max(0, daysBack)).flatMap { offset -> [CalendarEvent] in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: midnight) else { return [] }
            let weekday = calendar.component(.weekday, from: day)
            return templates.filter { $0.weekday == weekday }.compactMap { item in
                guard let start = calendar.date(bySettingHour: item.hour, minute: item.minute, second: 0, of: day) else { return nil }
                return CalendarEvent(
                    id: "demo-\(DayKey.string(from: day))-\(item.hour)",
                    calendarID: "demo",
                    title: item.title,
                    start: start,
                    end: start.addingTimeInterval(Double(item.length) * 60)
                )
            }
        }
        .sorted { $0.start < $1.start }
    }

    /// Hebt den Demo-Puls während der Termine passend an.
    public static func applyPulse(to days: [String: DayRecord], daysBack: Int, today: Date = Date()) -> [String: DayRecord] {
        var days = days
        for event in events(daysBack: daysBack, today: today) {
            let key = DayKey.string(from: event.start)
            guard var record = days[key], !record.hrSamples.isEmpty,
                  let rise = templates.first(where: { $0.title == event.title })?.pulse else { continue }
            let lead = 12.0 * 60
            for index in record.hrSamples.indices {
                let t = record.hrSamples[index].t
                guard t > event.start.addingTimeInterval(-lead), t < event.end.addingTimeInterval(lead) else { continue }
                let intoLead = min(t.timeIntervalSince(event.start) + lead, event.end.timeIntervalSince(t) + lead)
                record.hrSamples[index].bpm = min(195, record.hrSamples[index].bpm + rise * min(1, intoLead / (lead * 1.5)))
            }
            days[key] = record
        }
        return days
    }
}
