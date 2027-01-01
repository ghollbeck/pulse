import Foundation
import PulseCore

func runChartTests() {
    let day = ChartMath.day
    let hour = ChartMath.hour

    section("Zoom: Zeitfenster")
    let window = ChartWindow(start: 1000, span: 100)
    let zoomed = window.zoomed(by: 2, anchor: 0.25, spans: 10...1000)
    check(abs(zoomed.start + zoomed.span * 0.25 - 1025) < 1e-9 && zoomed.span == 50, "Punkt unter den Fingern bleibt beim Zoomen stehen")
    check(window.zoomed(by: 1000, anchor: 0.5, spans: 10...1000).span == 10, "Zoom endet an der kleinsten Breite")
    check(window.zoomed(by: .nan, anchor: 0.5, spans: 10...1000) == window, "NaN-Faktor wird ignoriert")
    check(window.clamped(to: 0...1050).end == 1050, "Fenster bleibt in den Grenzen")
    check(window.clamped(to: 1040...1060).end == 1060, "Zu breites Fenster liegt rechts an")
    let target = ChartWindow(start: 1040, span: 10)
    let middle = ChartWindow.interpolate(window, target, 0.5)
    check(abs(ChartWindow.interpolate(window, target, 0).start - window.start) < 1e-6, "Zoomfahrt beginnt am Start")
    check(abs(ChartWindow.interpolate(window, target, 1).start - 1040) < 1e-6, "Zoomfahrt endet am Ziel")
    check(abs(middle.span - sqrt(1000)) < 1e-6 && middle.start < 1040 && middle.end > 1050, "Unterwegs logarithmisch und Ziel im Bild")
    check(ChartLevel.nearest(to: 6 * day) == .week && ChartLevel.nearest(to: 14 * hour) == .halfDay, "Stufe folgt der Breite")

    section("Zoom: Detailstufen")
    let limits = [day, 10 * day, .infinity]
    let blended = stride(from: 0.1, through: 400, by: 0.37).allSatisfy { days in
        let weights = ChartMath.weights(limits, span: days * day)
        return abs(weights.reduce(0, +) - 1) < 1e-9 && weights.allSatisfy { $0 >= 0 }
    }
    check(blended, "Überblendung ergibt immer genau 100 %")
    check(ChartMath.weights([day], span: 5 * day)[0] == 0, "Begrenzte Reihe verschwindet weit draußen")
    let keys = (0..<40).map { DayKey.addDays("2026-03-01", $0) }
    let pairs = keys.enumerated().map { (key: $1, value: Double($0)) }
    let days = ChartBuilder.days(pairs)
    check(days.count == 40 && Set(days.map(\.segment)).count == 1, "Tage über die Zeitumstellung ohne Lücke")
    let weeks = ChartBuilder.weeks(pairs)
    check(weeks.count == 7 && weeks[0].mean == 0 && weeks[1].mean == 4, "Wochen beginnen am Montag")
    check(ChartBuilder.months(pairs).count == 2, "Monatsmittel")
    check(ChartBuilder.days([("2026-01-01", 1), ("2026-01-02", .nan), ("2026-02-01", 2)]).map(\.segment) == [0, 1], "NaN fällt weg, lange Lücke trennt")
    let minute = (0..<600).map { (index: Int) -> (t: Double, value: Double) in
        let gap: Double = index >= 300 ? 7200 : 0
        return (t: Double(index) * 60 + gap, value: Double(index % 7))
    }
    let buckets = ChartBuilder.buckets(minute, size: 300, maxGap: 600)
    check(buckets.count == 120 && buckets.last?.segment == 1 && buckets[0].hi == 4, "Zeitfenster mit Min/Max und Lücke")
    let lod = ChartLOD(unit: .day, maxSpan: .infinity, points: days)
    let visible = lod.visible(from: days[10].x0 + 1, to: days[12].x1 - 1)
    check(visible == 9..<14, "Sichtbarer Ausschnitt mit je einem Nachbarn (\(visible))")
    check(ChartLOD(unit: .day, maxSpan: 1, points: []).visible(from: 0, to: 1).isEmpty, "Leere Stufe")
    check(lod.nearest(to: days[5].x, tolerance: 1)?.mean == 5 && lod.nearest(to: days[0].x0 - day, tolerance: 60) == nil, "Ablesung trifft und lässt Lücken leer")

    section("Zoom: Zeitachse")
    var berlin = Calendar(identifier: .gregorian)
    berlin.timeZone = TimeZone(identifier: "Europe/Zurich")!
    let spring = berlin.date(from: DateComponents(year: 2026, month: 3, day: 28))!.timeIntervalSinceReferenceDate
    let ticks = ChartTicks.ticks(from: spring, to: spring + 3 * day, minSpacing: 5 * hour, calendar: berlin)
    let midnights = ticks.filter { $0.kind <= .day }.map { berlin.component(.hour, from: Date(timeIntervalSinceReferenceDate: $0.x)) }
    check(!midnights.isEmpty && midnights.allSatisfy { $0 == 0 }, "Tagesmarken bleiben bei der Zeitumstellung auf Mitternacht")
    check(Set(ticks.map(\.x)).count == ticks.count, "Keine doppelten Marken")
    let year = ChartTicks.ticks(from: spring, to: spring + 365 * day, minSpacing: 20 * day, calendar: berlin)
    check(year.allSatisfy { $0.kind <= .month } && year.count == 12, "Ein Jahr zeigt nur Monate (\(year.count))")

    let quarters = ChartTicks.ticks(from: spring, to: spring + 365 * day, minSpacing: 40 * day, calendar: berlin)
    check(quarters.filter { $0.kind == .month }.count == 3 && quarters.contains { $0.kind == .year }, "Eng: Jahresanfang und Quartale (\(quarters.count))")

    section("HRV-Glättung")
    let night = (0..<96).map { index -> (t: Double, value: Double) in
        (t: Double(index) * 300, value: 50 + 10 * sin(Double(index) / 20) + (index % 2 == 0 ? 8 : -8))
    }
    let curve = Smoothing.loess(night)
    let error = curve.map { abs($0.mean - (50 + 10 * sin($0.x / 300 / 20))) }.max() ?? 99
    check(error < 3.5, String(format: "Kurve folgt dem Verlauf statt dem Rauschen (max. %.1f ms)", error))
    let line = Smoothing.loess((0..<30).map { (t: Double($0) * 300, value: 40 + Double($0)) })
    check(line.allSatisfy { abs($0.mean - (40 + $0.x / 300)) < 1e-6 }, "Gerade bleibt Gerade, auch am Rand")
    let split = Smoothing.loess(night.filter { $0.t < 9000 || $0.t > 18_000 })
    check(Set(split.map(\.segment)).count == 2 && !split.contains { $0.x > 9000 && $0.x < 18_000 }, "Lücke wird nicht überbrückt")
    check(Smoothing.loess([(t: 0, value: 40), (t: 300, value: .nan)]).isEmpty, "Zu wenige Werte ergeben keine Kurve")
}

func runCalendarTests() {
    section("Kalender: Wirkung auf den Puls")
    let key = "2026-06-10"
    let midnight = DayKey.date(from: key)!
    @Sendable func at(_ hour: Double) -> Date { midnight.addingTimeInterval(hour * 3600) }
    var record = DayRecord(date: key)
    record.hrSamples = (0..<1440).map { minute in
        let hour = Double(minute) / 60
        return HRSample(t: at(hour), bpm: (14..<15).contains(hour) ? 95 : ((17..<18).contains(hour) ? 150 : 70))
    }
    record.workouts = [Workout(id: "w", name: "Run", start: at(17), end: at(18))]
    let days = [key: record]
    let pitch = CalendarEvent(id: "a", calendarID: "c", title: "Pitch", start: at(14), end: at(15))
    let impact = EventImpactEngine.impact(of: pitch, days: days)
    check(impact.map { abs($0.delta - 25) < 1.5 && $0.level == .high && $0.baseline == 70 } == true, "Aufregender Termin: +25 bpm (\(impact?.delta ?? -1))")
    check(impact?.before == 70, "Puls direkt davor")
    let calm = CalendarEvent(id: "b", calendarID: "c", title: "Calm", start: at(10), end: at(11))
    check(EventImpactEngine.impact(of: calm, days: days, otherEvents: [pitch])?.level == .calm, "Ruhiger Termin")
    check(EventImpactEngine.impact(of: CalendarEvent(id: "d", calendarID: "c", title: "", start: at(17.2), end: at(17.8)), days: days) == nil, "Sport zählt nicht als Aufregung")
    check(EventImpactEngine.impact(of: CalendarEvent(id: "e", calendarID: "c", title: "", start: at(0), end: at(24), isAllDay: true), days: days) == nil, "Ganztägig ohne Wertung")
    check(EventImpactEngine.impact(of: pitch, days: [:]) == nil, "Ohne Pulswerte keine Wertung")
    var broken = record
    broken.workouts = [Workout(id: "x", name: "", start: at(12), end: at(11))]
    check(EventImpactEngine.impact(of: pitch, days: [key: broken]) != nil, "Workout mit Ende vor Beginn stürzt nicht ab")

    section("Kalender: Google-Antworten")
    let protocolSession = URLSessionConfiguration.ephemeral
    protocolSession.protocolClasses = [CalendarStub.self]
    let client = GoogleCalendarClient(session: URLSession(configuration: protocolSession)) { "token" }
    CalendarStub.pages = [
        (200, #"{"nextPageToken":"p+2","items":[{"id":"1","summary":"Pitch","start":{"dateTime":"2026-06-10T14:00:00+02:00"},"end":{"dateTime":"2026-06-10T15:00:00+02:00"}},{"id":"2","status":"cancelled"},{"id":"3","summary":"No","start":{"dateTime":"2026-06-10T14:00:00Z"},"end":{"dateTime":"2026-06-10T15:00:00Z"},"attendees":[{"self":true,"responseStatus":"declined"}]}]}"#),
        (200, #"{"items":[{"id":"4","start":{"date":"2026-06-11"},"end":{"date":"2026-06-12"}}]}"#),
    ]
    let events = try? waitFor { try await client.events(calendarID: "a b@group.v.calendar.google.com", from: at(0), to: at(48)) }
    check(events?.map(\.title) == ["Pitch", ""] && events?.last?.isAllDay == true, "Seiten, Absagen, Ablehnungen und Ganztägiges")
    check(events?.first?.minutes == 60, "Zeitzone im Termin")
    check(CalendarStub.urls.first?.contains("a%20b%40group") == true, "Kalender-ID im Pfad kodiert")
    check(CalendarStub.urls.last?.contains("pageToken=p%2B2") == true, "Seitentoken bleibt unverändert")

    func failure(_ status: Int, _ body: String) -> CalendarError? {
        CalendarStub.pages = [(status, body)]
        do { _ = try waitFor { try await client.calendars() }; return nil } catch { return error as? CalendarError }
    }
    check(failure(403, #"{"error":{"status":"PERMISSION_DENIED","details":[{"reason":"SERVICE_DISABLED"}]}}"#) == .apiDisabled, "Ausgeschaltete API wird erkannt")
    check(failure(403, #"{"error":{"details":[{"reason":"ACCESS_TOKEN_SCOPE_INSUFFICIENT"}]}}"#) == .missingPermission, "Fehlendes Recht wird erkannt")
    check(failure(401, "") == .expired, "Abgelaufene Anmeldung wird erkannt")
    let tokens = TokenSet(accessToken: "a", refreshToken: nil, expiry: Date(), scope: CalendarScopes.list)
    check(!tokens.grants(CalendarScopes.read) && tokens.grants([CalendarScopes.list]), "Abgewähltes Häkchen fällt auf")

    section("Kalender: Speicher und Demo")
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    CalendarStore(directory: folder).replace(events: [calm, pitch], calendars: [DemoCalendar.calendar])
    let reloaded = CalendarStore(directory: folder)
    check(reloaded.events.map(\.id) == ["b", "a"] && reloaded.calendars.count == 1, "Speichern und Laden")
    reloaded.wipe()
    check(CalendarStore(directory: folder).events.isEmpty, "Löschen entfernt alles")
    let base = DemoData.generate(daysBack: 30, seed: 42)
    let demo = DemoCalendar.applyPulse(to: base, daysBack: 28)
    let demoEvents = DemoCalendar.events(daysBack: 28)
    let deltas = demoEvents.filter { $0.title == "Investor Pitch" }.compactMap { EventImpactEngine.impact(of: $0, days: demo, otherEvents: demoEvents)?.delta }
    check(!deltas.isEmpty && deltas.allSatisfy { $0 > 12 }, "Demo-Pitch ist sichtbar aufregend (\(deltas.map { Int($0) }))")
    try? FileManager.default.removeItem(at: folder)
}

private final class ResultBox<T>: @unchecked Sendable { var result: Result<T, Error>? }

private func waitFor<T>(_ work: @escaping @Sendable () async throws -> T) throws -> T {
    let box = ResultBox<T>()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        do { box.result = .success(try await work()) } catch { box.result = .failure(error) }
        done.signal()
    }
    done.wait()
    return try box.result!.get()
}

final class CalendarStub: URLProtocol {
    nonisolated(unsafe) static var pages: [(Int, String)] = [] { didSet { if pages.count > oldValue.count { urls = [] } } }
    nonisolated(unsafe) static var urls: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.urls.append(request.url?.absoluteString ?? "")
        let page = Self.pages.isEmpty ? (500, "") : Self.pages.removeFirst()
        let response = HTTPURLResponse(url: request.url!, statusCode: page.0, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(page.1.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

func runEventLabelTests() {
    section("Kalender: Namen statt Punkte")
    check(EventKind.detect("Investor Pitch") == .presentation && EventKind.detect("Abschlusspräsentation BSc") == .presentation, "Präsentation erkannt")
    check(EventKind.detect("Job Interview") == .interview && EventKind.detect("Vorstellungsgespräch ETH") == .interview, "Interview erkannt")
    check(EventKind.detect("Stalker film night") == nil && EventKind.detect("Gym training") == nil, "Kurze Wörter nur allein")
    check(EventLabel(title: "  ", level: .high, repeats: 1, language: .en) == nil, "Ohne Titel kein Name")
    let long = EventLabel(title: "Quarterly planning with everyone", level: nil, repeats: 1, language: .en)
    check(long?.text == "Quarterly…", "Lange Titel enden am Wort (\(long?.text ?? "-"))")
    let standup = EventLabel(title: "Team Standup", level: .calm, repeats: 50, language: .en)!
    let pitch = EventLabel(title: "Investor Pitch", level: .high, repeats: 17, language: .de)!
    check(standup.importance < 1 && pitch.importance >= EventLabel.notable && pitch.text == "Präsentation", "Routine zählt wenig, Auftritte viel")

    let day = ChartMath.day
    let items = (0..<40).map { EventLabelLayout.Item(id: $0, x: Double($0) * day / 5, width: 70, importance: 40 - $0) }
    let week = EventLabelLayout(items, window: ChartWindow(start: 0, span: 7 * day), width: 300)
    check(week.placed.count == 3, "Höchstens drei Namen je Woche")
    let sorted = week.placed.sorted { $0.left < $1.left }
    check(zip(sorted, sorted.dropFirst()).allSatisfy { $0.left + $0.width <= $1.left } && sorted.allSatisfy { $0.left >= 0 && $0.left + $0.width <= 300 }, "Namen überlappen nicht und bleiben im Bild")
    check(EventLabelLayout(items.suffix(20).map { $0 }, window: ChartWindow(start: 0, span: 30 * day), width: 300).placed.allSatisfy { items[$0.id].importance >= EventLabel.notable }, "Im Monat nur Wichtiges")

    section("Diagramme: 12 Stunden oder Woche")
    let half = ChartWindow(start: 10 * day, span: day / 2)
    check(ChartRhythm.intraday.window(for: half) == half, "Laufende Werte zeigen die Stunden")
    let daily = ChartRhythm.daily.window(for: half)
    check(daily.span == 7 * day && abs(daily.start + daily.span / 2 - 10.25 * day) < 1, "Tageswerte bleiben bei der Woche")
    let night = ChartRhythm.nightly.window(for: half, nights: [9.1 * day, 10.1 * day, 11.1 * day])
    check(night.span == day / 2 && abs(night.start + day / 4 - 10.1 * day) < 1, "Schlaf zeigt die nächste Nacht")
    check(ChartRhythm.nightly.window(for: half, nights: [2 * day]) == half, "Ohne Nacht in der Nähe bleibt das Fenster")
    let month = ChartWindow(start: 0, span: 30 * day)
    check(ChartRhythm.daily.window(for: month) == month && ChartLevel.active([.halfDay, .week], span: month.span) == nil, "Weiter draußen ist nichts markiert")
}
