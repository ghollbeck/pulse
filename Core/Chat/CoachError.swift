import Foundation

/// Alles, was zwischen Frage und Antwort schiefgehen kann, so unterschieden,
/// wie der Nutzer darauf reagieren muss.
public enum CoachError: Error, Codable, Hashable, Sendable {
    // Anmeldung
    case notSignedIn
    case signInDeclined
    case signInFailed(String)
    /// Angemeldet, aber ohne Erlaubnis, den ChatGPT-Tarif zu nutzen.
    case planNotEnabled
    case sessionExpired
    case invalidAPIKey

    // Kontingent und Berechtigung
    case usageLimit
    case usageUnavailable
    case notEligible
    case rateLimited
    case quotaExhausted
    case forbidden(String)

    // Anfrage
    case unsupported(String)
    case modelUnavailable
    case conversationTooLong
    case blocked
    case toolLimit

    // Transport
    case offline
    case interrupted
    case server(String)

    public enum Action: Sendable {
        case retry, manageUsage, signIn, enablePlan, settings, newChat
    }

    public var action: Action {
        switch self {
        case .usageLimit: return .manageUsage
        case .notSignedIn, .signInDeclined, .signInFailed, .sessionExpired: return .signIn
        case .planNotEnabled: return .enablePlan
        case .invalidAPIKey, .quotaExhausted, .modelUnavailable, .notEligible, .unsupported: return .settings
        case .conversationTooLong: return .newChat
        case .usageUnavailable, .rateLimited, .forbidden, .blocked, .toolLimit, .offline, .interrupted, .server:
            return .retry
        }
    }

    public func message(_ language: PulseLanguage) -> String {
        func loc(_ de: String, _ en: String) -> String { language == .de ? de : en }
        func with(_ text: String, _ detail: String) -> String { detail.isEmpty ? text : "\(text) (\(detail))" }
        switch self {
        case .notSignedIn:
            return loc("Melde dich mit ChatGPT an, um mit dem Coach zu schreiben.", "Sign in with ChatGPT to chat with the coach.")
        case .signInDeclined:
            return loc("Die Anmeldung wurde abgelehnt. Es wurde nichts verbunden.", "Sign-in was declined. Nothing was connected.")
        case .signInFailed(let detail):
            return with(loc("Die Anmeldung hat nicht geklappt.", "Sign-in did not work."), detail)
        case .planNotEnabled:
            return loc("Du bist angemeldet, aber Pulse darf deinen ChatGPT-Tarif nicht nutzen. Erlaube es oder hinterlege einen API-Schlüssel.", "You are signed in, but Pulse is not allowed to use your ChatGPT plan. Allow it, or add an API key.")
        case .sessionExpired:
            return loc("Deine ChatGPT-Anmeldung ist abgelaufen oder wurde getrennt. Melde dich neu an.", "Your ChatGPT sign-in expired or was disconnected. Please sign in again.")
        case .invalidAPIKey:
            return loc("OpenAI hat den API-Schlüssel nicht akzeptiert.", "OpenAI did not accept the API key.")
        case .usageLimit:
            return loc("Nutzungslimit erreicht. Das Limit deines ChatGPT-Tarifs oder ein Limit für Pulse greift. Du siehst beides in den ChatGPT-Einstellungen.", "Usage limit reached. Either your ChatGPT plan limit or a limit set for Pulse applies. You can review both in ChatGPT settings.")
        case .usageUnavailable:
            return loc("OpenAI kann dein Kontingent gerade nicht prüfen. Versuche es gleich noch einmal.", "OpenAI cannot check your usage right now. Try again shortly.")
        case .notEligible:
            return loc("Für dieses Konto oder diesen Workspace ist die Nutzung des ChatGPT-Tarifs in anderen Apps nicht verfügbar. Alternativ geht ein API-Schlüssel.", "Using the ChatGPT plan in other apps is not available for this account or workspace. An API key works instead.")
        case .rateLimited:
            return loc("Zu viele Anfragen in kurzer Zeit. Warte einen Moment.", "Too many requests in a short time. Wait a moment.")
        case .quotaExhausted:
            return loc("Das Guthaben deines OpenAI-API-Kontos ist aufgebraucht.", "Your OpenAI API account has run out of credit.")
        case .forbidden(let detail):
            return with(loc("OpenAI hat die Anfrage nicht zugelassen, zum Beispiel wegen der Region.", "OpenAI did not allow this request, for example because of your region."), detail)
        case .unsupported(let detail):
            return with(loc("Dieses Modell unterstützt die Anfrage nicht. Wähle ein anderes.", "This model does not support the request. Choose another one."), detail)
        case .modelUnavailable:
            return loc("Dieses Modell steht deinem Konto nicht zur Verfügung. Wähle ein anderes.", "This model is not available for your account. Choose another one.")
        case .conversationTooLong:
            return loc("Diese Unterhaltung ist zu lang geworden. Beginne eine neue.", "This conversation has become too long. Start a new one.")
        case .blocked:
            return loc("OpenAI hat die Antwort aus Richtliniengründen abgebrochen. Formuliere die Frage anders.", "OpenAI stopped the answer for policy reasons. Try rephrasing the question.")
        case .toolLimit:
            return loc("Der Coach hat zu viele Daten nachgeschlagen, ohne fertig zu werden. Stelle eine engere Frage.", "The coach looked up too much data without finishing. Ask a narrower question.")
        case .offline:
            return loc("Keine Internetverbindung.", "No internet connection.")
        case .interrupted:
            return loc("Die Verbindung ist mitten in der Antwort abgebrochen.", "The connection dropped in the middle of the answer.")
        case .server(let detail):
            return with(loc("OpenAI antwortet gerade nicht richtig.", "OpenAI is having trouble right now."), detail)
        }
    }

    // MARK: - Zuordnung

    /// Ordnet eine Fehlerantwort zu. `body` ist entweder ein API-Fehlerobjekt
    /// oder bei der Zulassung des Tarifs auch nur `{"detail": "…"}`.
    public static func from(status: Int, body: JSONValue?, requestID: String?, usesPlan: Bool) -> CoachError {
        let error = body?["error"]
        let code = error?["code"]?.stringValue ?? error?.stringValue ?? body?["code"]?.stringValue
        let type = error?["type"]?.stringValue
        let param = error?["param"]?.stringValue
        let text = error?["message"]?.stringValue ?? body?["detail"]?.stringValue
        if let code, let known = from(code: code, param: param) { return known }
        if let type, let known = from(code: type, param: param) { return known }

        let detail = diagnostic(status: status, code: code, text: text, requestID: requestID)
        switch status {
        case 401: return usesPlan ? .sessionExpired : .invalidAPIKey
        case 403: return .forbidden(detail)
        case 404: return .modelUnavailable
        case 429: return .rateLimited
        case 400, 422: return .unsupported(param ?? detail)
        default: return .server(detail)
        }
    }

    /// Zuordnung über den Fehlercode, für HTTP-Fehler und `response.failed`.
    public static func from(code: String, param: String? = nil) -> CoachError? {
        switch code {
        case "subscription_sharing_usage_limit_exceeded": return .usageLimit
        case "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable": return .usageUnavailable
        case "subscription_sharing_user_not_eligible": return .notEligible
        case "subscription_sharing_unsupported_capability": return .unsupported(param ?? code)
        case "subscription_sharing_route_not_supported",
             "chatpass_v2_scope_not_authorized",
             "chatpass_v2_invalid_authorization_context": return .forbidden(code)
        case "subscription_sharing_invalid_user": return .sessionExpired
        case "invalid_api_key": return .invalidAPIKey
        case "insufficient_quota", "billing_hard_limit_reached": return .quotaExhausted
        case "rate_limit_exceeded": return .rateLimited
        case "model_not_found": return .modelUnavailable
        case "context_length_exceeded": return .conversationTooLong
        case "invalid_prompt", "bio_policy", "misalignment_policy_violation", "content_filter": return .blocked
        default: return nil
        }
    }

    public static func from(_ error: Error) -> CoachError {
        if let error = error as? CoachError { return error }
        guard let error = error as? URLError else { return .server("") }
        switch error.code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .cannotFindHost, .dnsLookupFailed:
            return .offline
        case .networkConnectionLost: return .interrupted
        default: return .server("\(error.code.rawValue)")
        }
    }

    /// Kurzer Diagnosetext. Alles, was wie ein Token oder Schlüssel aussieht,
    /// wird entfernt: OpenAI wiederholt Schlüssel teils in der Fehlermeldung.
    static func diagnostic(status: Int, code: String?, text: String?, requestID: String?) -> String {
        var parts = ["HTTP \(status)"]
        if let code { parts.append(redacted(code)) } else if let text { parts.append(String(redacted(text).prefix(160))) }
        if let requestID { parts.append(requestID) }
        return parts.joined(separator: ", ")
    }

    static func redacted(_ text: String) -> String {
        text.replacingOccurrences(
            of: #"(sk-|eyJ)[A-Za-z0-9_\-\.\*]+"#, with: "…", options: .regularExpression
        )
    }
}

extension CoachError: LocalizedError {
    public var errorDescription: String? { message(.en) }
}
