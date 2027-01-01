import EventKit
import Foundation
import Observation

/// Kalenderanbindung: Google direkt oder die Kalender des iPhones. Eigenes
/// Modell neben dem AppModel, weil Termine unabhängig von den Messdaten sind.
@MainActor
@Observable
final class CalendarModel {
    enum Source: String { case google, device }

    static let shared = CalendarModel()

    private enum Keys {
        static let source = "calendar.source"
        static let visible = "calendar.showOnCharts"
        static let hidden = "calendar.hiddenIDs"
        static let coach = "calendar.shareWithCoach"
    }

    private(set) var source: Source?
    private(set) var events: [CalendarEvent] = []
    private(set) var calendars: [CalendarInfo] = []
    private(set) var syncedAt: Date?
    private(set) var isLoading = false
    private(set) var problem: Problem?
    private(set) var impacts: [String: EventImpact] = [:]
    private(set) var chartEvents: [ZoomEvent] = []
    private var isDemo = false

    enum Problem: Equatable {
        case google(CalendarError)
        case deviceDenied
        case other(String)
    }

    var showsOnCharts: Bool {
        didSet {
            defaults.set(showsOnCharts, forKey: Keys.visible)
            rebuildChartEvents()
        }
    }
    /// Ob der Coach Termine nachschlagen darf.
    var sharesWithCoach: Bool {
        didSet { defaults.set(sharesWithCoach, forKey: Keys.coach) }
    }
    private(set) var hiddenCalendars: Set<String> {
        didSet { defaults.set(Array(hiddenCalendars), forKey: Keys.hidden) }
    }

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private let store = CalendarStore(directory: AppModel.dataDirectory)
    @ObservationIgnored private let auth = GoogleAuth(keychainAccount: "google-calendar", scopes: CalendarScopes.read)
    @ObservationIgnored private let eventStore = EKEventStore()
    @ObservationIgnored private var days: [String: DayRecord] = [:]
    @ObservationIgnored private var impactTask: Task<Void, Never>?

    /// So weit reichen Termine zurück.
    private static let daysBack = 366

    var isConnected: Bool { source != nil }
    var hasEvents: Bool { isConnected || isDemo }

    private init() {
        source = UserDefaults.standard.string(forKey: Keys.source).flatMap(Source.init(rawValue:))
        showsOnCharts = (UserDefaults.standard.object(forKey: Keys.visible) as? Bool) ?? true
        sharesWithCoach = (UserDefaults.standard.object(forKey: Keys.coach) as? Bool) ?? true
        hiddenCalendars = Set(UserDefaults.standard.stringArray(forKey: Keys.hidden) ?? [])
        events = store.events
        calendars = store.calendars
        syncedAt = store.syncedAt
    }

    func event(_ id: String) -> CalendarEvent? { events.first { $0.id == id } }

    var visibleEvents: [CalendarEvent] {
        events.filter { !hiddenCalendars.contains($0.calendarID) }
    }

    func setCalendar(_ id: String, visible: Bool) {
        if visible { hiddenCalendars.remove(id) } else { hiddenCalendars.insert(id) }
        recomputeImpacts()
    }

    // MARK: Messdaten

    /// Vom AppModel nach jeder Neuberechnung aufgerufen.
    func dataChanged(days: [String: DayRecord], demo: Bool) {
        self.days = days
        if demo != isDemo {
            isDemo = demo
            if demo {
                events = DemoCalendar.events(daysBack: 120)
                calendars = [DemoCalendar.calendar]
            } else {
                events = store.events
                calendars = store.calendars
            }
        }
        recomputeImpacts()
    }

    private func recomputeImpacts() {
        impactTask?.cancel()
        rebuildChartEvents()
        let events = visibleEvents
        let days = days
        impactTask = Task {
            let result = await Task.detached(priority: .utility) { () -> [String: EventImpact] in
                let timed = events.filter { !$0.isAllDay }
                var result: [String: EventImpact] = [:]
                for event in timed where !(days[DayKey.string(from: event.start)]?.hrSamples.isEmpty ?? true) {
                    let near = timed.filter { abs($0.start.timeIntervalSince(event.start)) < 14 * 3600 }
                    result[event.id] = EventImpactEngine.impact(of: event, days: days, otherEvents: near)
                }
                return result
            }.value
            guard !Task.isCancelled else { return }
            impacts = result
            rebuildChartEvents()
        }
    }

    private func rebuildChartEvents() {
        guard showsOnCharts else {
            chartEvents = []
            return
        }
        let timed = visibleEvents.filter { !$0.isAllDay }
        let repeats = Dictionary(timed.map { (EventLabel.plain($0.title), 1) }, uniquingKeysWith: +)
        chartEvents = timed.compactMap { event -> ZoomEvent? in
            let level = impacts[event.id]?.level
            guard let label = EventLabel(
                title: event.title, level: level,
                repeats: repeats[EventLabel.plain(event.title)] ?? 1, language: PulseLanguage.current
            ) else { return nil }
            return ZoomEvent(
                id: event.id, title: event.title,
                label: label.text, labelWidth: ZoomEvent.width(label.text), importance: label.importance,
                x0: event.start.timeIntervalSinceReferenceDate, x1: event.end.timeIntervalSinceReferenceDate,
                level: level
            )
        }
        // Wichtiges zuerst, bei Gleichstand das Neuere.
        .sorted { ($0.importance, $0.x0, $0.id) > ($1.importance, $1.x0, $1.id) }
    }

    // MARK: Verbinden

    func connectGoogle(clientID: String) async {
        problem = nil
        let config = GoogleOAuthConfig(clientID: clientID)
        let pkce = PKCE()
        let state = UUID().uuidString
        guard let scheme = config.reversedClientScheme,
              let url = auth.authorizationURL(config: config, pkce: pkce, state: state) else {
            problem = .other(AuthError.invalidClientID.errorDescription ?? "")
            return
        }
        guard let callback = try? await WebAuthenticator.shared.authenticate(url: url, callbackScheme: scheme) else { return }
        guard let code = GoogleAuth.extractCode(from: callback, expectedState: state) else {
            problem = .google(.missingPermission)
            return
        }
        do {
            let tokens = try await auth.exchange(code: code, pkce: pkce, config: config)
            guard tokens.grants(CalendarScopes.read) else {
                auth.disconnect()
                problem = .google(.missingPermission)
                return
            }
            setSource(.google)
            await refresh(clientID: clientID)
        } catch {
            problem = .other(error.localizedDescription)
        }
    }

    func connectDevice() async {
        problem = nil
        let granted = (try? await eventStore.requestFullAccessToEvents()) ?? false
        guard granted else {
            problem = .deviceDenied
            return
        }
        setSource(.device)
        await refresh(clientID: "")
    }

    private func setSource(_ next: Source?) {
        source = next
        if let next { defaults.set(next.rawValue, forKey: Keys.source) } else { defaults.removeObject(forKey: Keys.source) }
        hiddenCalendars = []
    }

    func disconnect() {
        auth.disconnect()
        store.wipe()
        setSource(nil)
        problem = nil
        syncedAt = nil
        if !isDemo {
            events = []
            calendars = []
        }
        impacts = [:]
        recomputeImpacts()
    }

    // MARK: Laden

    func refresh(clientID: String) async {
        guard let source, !isLoading, !isDemo else { return }
        isLoading = true
        defer { isLoading = false }
        let from = Calendar.current.date(byAdding: .day, value: -Self.daysBack, to: Date()) ?? Date()
        let to = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
        do {
            let loaded: (events: [CalendarEvent], calendars: [CalendarInfo])
            switch source {
            case .google: loaded = try await loadGoogle(clientID: clientID, from: from, to: to)
            case .device: loaded = loadDevice(from: from, to: to)
            }
            // Zwischendurch getrennt: Ergebnis verwerfen.
            guard self.source == source, !isDemo else { return }
            store.replace(events: loaded.events, calendars: loaded.calendars)
            events = store.events
            calendars = store.calendars
            syncedAt = store.syncedAt
            problem = source == .device && EKEventStore.authorizationStatus(for: .event) != .fullAccess ? .deviceDenied : nil
            recomputeImpacts()
        } catch is CancellationError {
            return
        } catch let error as CalendarError {
            problem = .google(error)
        } catch let error as AuthError {
            if case .network = error { problem = .google(.offline) } else { problem = .google(.expired) }
        } catch {
            problem = .other(error.localizedDescription)
        }
    }

    private func loadGoogle(clientID: String, from: Date, to: Date) async throws -> ([CalendarEvent], [CalendarInfo]) {
        let config = GoogleOAuthConfig(clientID: clientID)
        let auth = auth
        let client = GoogleCalendarClient { try await auth.validAccessToken(config: config) }
        let calendars = try await client.calendars()
        var events: [CalendarEvent] = []
        for calendar in calendars where !hiddenCalendars.contains(calendar.id) {
            do {
                events += try await client.events(calendarID: calendar.id, from: from, to: to)
            } catch CalendarError.http(let code) where code == 404 || code == 403 {
                continue // einzelner Kalender nicht lesbar, z. B. nur Frei/Gebucht
            }
        }
        return (events, calendars)
    }

    private func loadDevice(from: Date, to: Date) -> ([CalendarEvent], [CalendarInfo]) {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return ([], []) }
        let sources = eventStore.calendars(for: .event)
        let predicate = eventStore.predicateForEvents(withStart: from, end: to, calendars: nil)
        let events = eventStore.events(matching: predicate).compactMap { event -> CalendarEvent? in
            let declined = event.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } ?? false
            guard let start = event.startDate, let end = event.endDate, event.status != .canceled, !declined else { return nil }
            // Wiederholungen teilen sich die Kennung, erst der Beginn macht sie eindeutig.
            let id = "\(event.eventIdentifier ?? event.calendarItemIdentifier)/\(Int(start.timeIntervalSince1970))"
            return CalendarEvent(id: id, calendarID: event.calendar.calendarIdentifier, title: event.title ?? "", start: start, end: end, isAllDay: event.isAllDay)
        }
        return (events, sources.map { CalendarInfo(id: $0.calendarIdentifier, name: "\($0.title) · \($0.source.title)") })
    }
}
