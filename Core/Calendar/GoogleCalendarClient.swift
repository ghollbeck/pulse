import Foundation

public enum CalendarScopes {
    public static let list = "https://www.googleapis.com/auth/calendar.calendarlist.readonly"
    public static let events = "https://www.googleapis.com/auth/calendar.events.readonly"
    /// So eng wie möglich: Kalenderliste und Termine, beides nur lesend.
    public static let read = [list, events]
}

public enum CalendarError: Error, Equatable, LocalizedError, Sendable {
    case apiDisabled
    case missingPermission
    case expired
    case offline
    case http(Int)

    public var errorDescription: String? { message(.en) }

    public func message(_ language: PulseLanguage) -> String {
        let de = language == .de
        switch self {
        case .apiDisabled:
            return de ? "Die Google Calendar API ist in deinem Google-Cloud-Projekt noch nicht eingeschaltet." : "The Google Calendar API isn't turned on in your Google Cloud project yet."
        case .missingPermission:
            return de ? "Der Kalenderzugriff wurde bei Google nicht vollständig erlaubt. Bitte neu verbinden und beide Häkchen setzen." : "Calendar access wasn't fully allowed at Google. Reconnect and tick both boxes."
        case .expired:
            return de ? "Die Kalender-Anmeldung ist abgelaufen. Bitte neu verbinden." : "The calendar sign-in has expired. Please reconnect."
        case .offline:
            return de ? "Google Kalender ist gerade nicht erreichbar." : "Google Calendar can't be reached right now."
        case .http(let code):
            return de ? "Google Kalender antwortete mit Fehler \(code)." : "Google Calendar answered with error \(code)."
        }
    }
}

/// Liest Kalender und Termine über die Google Calendar API v3.
public struct GoogleCalendarClient: Sendable {
    private let token: @Sendable () async throws -> String
    private let session: URLSession
    private static let base = "https://www.googleapis.com/calendar/v3"

    public init(session: URLSession = .shared, token: @escaping @Sendable () async throws -> String) {
        self.session = session
        self.token = token
    }

    public func calendars() async throws -> [CalendarInfo] {
        struct Page: Decodable {
            struct Item: Decodable {
                let id: String
                let summary: String?
                let summaryOverride: String?
                let primary: Bool?
            }
            let items: [Item]?
            let nextPageToken: String?
        }
        var result: [CalendarInfo] = []
        var pageToken: String?
        repeat {
            let page: Page = try await get("/users/me/calendarList", [
                "maxResults": "250",
                "fields": "nextPageToken,items(id,summary,summaryOverride,primary)",
                "pageToken": pageToken,
            ])
            result += (page.items ?? []).map {
                CalendarInfo(id: $0.id, name: $0.summaryOverride ?? $0.summary ?? $0.id, isPrimary: $0.primary ?? false)
            }
            pageToken = page.nextPageToken
        } while pageToken != nil
        return result
    }

    public func events(calendarID: String, from: Date, to: Date) async throws -> [CalendarEvent] {
        var result: [CalendarEvent] = []
        var pageToken: String?
        let formatter = ISO8601DateFormatter()
        guard let encoded = calendarID.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return [] }
        repeat {
            let page: EventPage = try await get("/calendars/\(encoded)/events", [
                "singleEvents": "true",
                "orderBy": "startTime",
                "maxResults": "2500",
                "timeMin": formatter.string(from: from),
                "timeMax": formatter.string(from: to),
                "fields": "nextPageToken,items(id,status,summary,start,end,eventType,attendees(self,responseStatus))",
                "pageToken": pageToken,
            ])
            result += (page.items ?? []).compactMap { $0.event(calendarID: calendarID) }
            pageToken = page.nextPageToken
        } while pageToken != nil
        return result
    }

    // MARK: Antwortformat

    struct EventPage: Decodable {
        let items: [Item]?
        let nextPageToken: String?

        struct Moment: Decodable {
            let date: String?
            let dateTime: String?
        }

        struct Attendee: Decodable {
            let isSelf: Bool?
            let responseStatus: String?
            enum CodingKeys: String, CodingKey {
                case isSelf = "self"
                case responseStatus
            }
        }

        struct Item: Decodable {
            let id: String
            let status: String?
            let summary: String?
            let start: Moment?
            let end: Moment?
            let eventType: String?
            let attendees: [Attendee]?

            /// Abgesagte und abgelehnte Termine sowie reine Ortsangaben fallen weg.
            func event(calendarID: String) -> CalendarEvent? {
                guard status != "cancelled", eventType != "workingLocation",
                      !(attendees ?? []).contains(where: { $0.isSelf == true && $0.responseStatus == "declined" }) else { return nil }
                let title = summary ?? ""
                if let from = start?.dateTime.flatMap(Self.parse), let to = end?.dateTime.flatMap(Self.parse) {
                    return CalendarEvent(id: "\(calendarID)/\(id)", calendarID: calendarID, title: title, start: from, end: to)
                }
                if let from = start?.date.flatMap(DayKey.date(from:)), let to = end?.date.flatMap(DayKey.date(from:)) {
                    return CalendarEvent(id: "\(calendarID)/\(id)", calendarID: calendarID, title: title, start: from, end: to, isAllDay: true)
                }
                return nil
            }

            static func parse(_ raw: String) -> Date? {
                let plain = ISO8601DateFormatter()
                if let date = plain.date(from: raw) { return date }
                plain.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                return plain.date(from: raw)
            }
        }
    }

    // MARK: Netz

    private func get<T: Decodable>(_ path: String, _ query: [String: String?]) async throws -> T {
        var components = URLComponents(string: Self.base + path)
        // Fertig kodiert setzen: "+" in Zeitangaben und Tokens bliebe sonst ein Leerzeichen.
        components?.percentEncodedQuery = GoogleAuth.formEncode(query.compactMapValues { $0 })
        guard let url = components?.url else { throw CalendarError.http(0) }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw CalendarError.offline
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Self.error(status: status, body: data) }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw CalendarError.http(status)
        }
    }

    static func error(status: Int, body: Data) -> CalendarError {
        let text = String(decoding: body.prefix(4000), as: UTF8.self)
        if status == 401 { return .expired }
        if status == 403 {
            if text.contains("SERVICE_DISABLED") || text.contains("accessNotConfigured") { return .apiDisabled }
            if text.contains("insufficient") || text.contains("SCOPE") { return .missingPermission }
        }
        return .http(status)
    }
}
