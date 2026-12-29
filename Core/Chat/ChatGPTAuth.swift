import Foundation
import Security

/// Eine Registrierung von Pulse bei einem ChatGPT-Konto. Die Client-ID gehört
/// fest zu Konto und Workspace und bleibt nach dem Abmelden erhalten, damit
/// die nächste Anmeldung keine zweite Registrierung anlegt.
public struct ChatGPTAccount: Codable, Identifiable, Sendable {
    public var clientID: String
    public var subject: String
    public var email: String?
    public var name: String?
    public var scopes: Set<String> = []
    public var idToken: String?
    public var accessToken: String?
    public var refreshToken: String?
    public var expiry: Date?
    public var earliestRefresh: Date?

    public init(clientID: String, subject: String, email: String? = nil, name: String? = nil) {
        self.clientID = clientID
        self.subject = subject
        self.email = email
        self.name = name
    }

    public var id: String { clientID }
    public var isSignedIn: Bool { accessToken != nil || refreshToken != nil }
    public var planEnabled: Bool { isSignedIn && scopes.contains(ChatGPTOAuth.planScope) }

    mutating func clearTokens() {
        accessToken = nil
        refreshToken = nil
        expiry = nil
        earliestRefresh = nil
        scopes = []
    }
}

/// Ablage für Geheimnisse, im Test durch einen Speicher ersetzt.
public protocol SecretStore: Sendable {
    func load(_ name: String) -> Data?
    @discardableResult func save(_ data: Data, _ name: String) -> Bool
    func delete(_ name: String)
}

/// Keychain, nur auf diesem Gerät und nicht im Backup.
public struct KeychainSecrets: SecretStore {
    private let service = "com.gaborhollbeck.pulse.coach"
    public init() {}
    public func load(_ name: String) -> Data? { Keychain.load(service: service, account: name) }
    public func save(_ data: Data, _ name: String) -> Bool {
        Keychain.save(data, service: service, account: name,
                      accessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly)
    }
    public func delete(_ name: String) { Keychain.delete(service: service, account: name) }
}

/// Folgt keinen Weiterleitungen: Tokens gehen nur an die feste Adresse.
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    static let shared = NoRedirects()
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

public extension URLSession {
    /// Ohne Cache und Cookies auf der Platte.
    static let coach: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 120
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()
}

/// Verwaltet ChatGPT-Konten und ihre Tokens. Als Actor, damit nie zwei
/// Erneuerungen um denselben rotierenden Refresh-Token konkurrieren.
public actor ChatGPTAuth {
    private struct Vault: Codable {
        var accounts: [ChatGPTAccount] = []
        var active: String?
    }

    private static let vaultName = "chatgpt"
    private static let hostName = "host-id"

    private let secrets: SecretStore
    private let session: URLSession
    private let pause: @Sendable (TimeInterval) async -> Void
    private var refreshes: [String: Task<ChatGPTAccount, Error>] = [:]

    public init(
        secrets: SecretStore = KeychainSecrets(),
        session: URLSession = .coach,
        pause: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.secrets = secrets
        self.session = session
        self.pause = pause
    }

    // MARK: - Konten

    private var vault: Vault {
        get { secrets.load(Self.vaultName).flatMap { try? JSONDecoder().decode(Vault.self, from: $0) } ?? Vault() }
        set {
            if let data = try? JSONEncoder().encode(newValue) { secrets.save(data, Self.vaultName) }
        }
    }

    public var accounts: [ChatGPTAccount] { vault.accounts }

    public var activeAccount: ChatGPTAccount? {
        let vault = vault
        return vault.accounts.first { $0.clientID == vault.active }
    }

    /// Wechselt zu einem gespeicherten Konto, das noch angemeldet ist.
    public func activate(_ clientID: String) {
        var copy = vault
        guard copy.accounts.contains(where: { $0.clientID == clientID && $0.isSignedIn }) else { return }
        copy.active = clientID
        vault = copy
    }

    /// Kennung dieser Installation: einmal erzeugt, danach immer dieselbe.
    public func hostID() -> String {
        if let data = secrets.load(Self.hostName) { return String(decoding: data, as: UTF8.self) }
        let id = "urn:uuid:" + UUID().uuidString.lowercased()
        secrets.save(Data(id.utf8), Self.hostName)
        return id
    }

    private func store(_ account: ChatGPTAccount, activate: Bool) throws {
        var copy = vault
        if let index = copy.accounts.firstIndex(where: { $0.clientID == account.clientID }) {
            copy.accounts[index] = account
        } else {
            copy.accounts.append(account)
        }
        if activate { copy.active = account.clientID }
        guard let data = try? JSONEncoder().encode(copy), secrets.save(data, Self.vaultName) else {
            throw CoachError.signInFailed("Keychain")
        }
    }

    // MARK: - Anmeldung abschließen

    /// Tauscht den Code ein, prüft das ID-Token und speichert erst dann.
    public func finish(_ callback: ChatGPTOAuth.Callback, attempt: ChatGPTOAuth.Attempt) async throws -> ChatGPTAccount {
        let (status, body, _) = try await post(ChatGPTOAuth.tokenURL, [
            ("grant_type", "authorization_code"),
            ("client_id", callback.clientID),
            ("code", callback.code),
            ("code_verifier", attempt.pkce.verifier),
            ("redirect_uri", attempt.redirectURI),
            ("resource", ChatGPTOAuth.resource),
        ])
        guard status == 200, let idToken = body?["id_token"]?.stringValue,
              body?["access_token"]?.stringValue != nil else {
            throw CoachError.signInFailed(Self.errorCode(body) ?? "HTTP \(status)")
        }

        let (data, response) = try await session.data(for: URLRequest(url: ChatGPTOAuth.jwksURL), delegate: NoRedirects.shared)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let jwks = JSONValue.parse(data) else {
            throw CoachError.signInFailed("JWKS")
        }
        let identity = try IDTokenValidator.validate(
            idToken, jwks: jwks, clientID: callback.clientID, nonce: attempt.nonce
        )
        if let known = attempt.account, known.subject != identity.subject {
            throw CoachError.signInFailed("account")
        }

        var account = ChatGPTAccount(
            clientID: callback.clientID, subject: identity.subject, email: identity.email, name: identity.name
        )
        account.idToken = idToken
        Self.apply(body, to: &account)
        try store(account, activate: true)
        return account
    }

    private static func apply(_ body: JSONValue?, to account: inout ChatGPTAccount) {
        account.accessToken = body?["access_token"]?.stringValue
        // Bei jeder Erneuerung kommt ein neuer Refresh-Token, der alte ist verbraucht.
        if let refresh = body?["refresh_token"]?.stringValue { account.refreshToken = refresh }
        account.expiry = Date().addingTimeInterval(body?["expires_in"]?.doubleValue ?? 3600)
        if let scope = body?["scope"]?.stringValue {
            account.scopes = Set(scope.split(separator: " ").map(String.init))
        }
        let earliest = body?["earliest_refresh_at"]
        account.earliestRefresh = earliest?.doubleValue.map(Date.init(timeIntervalSince1970:))
            ?? earliest?.stringValue.flatMap { ISO8601DateFormatter().date(from: $0) }
    }

    // MARK: - Zugriff

    /// Gültiger Access-Token des aktiven Kontos. `rejected` ist ein Token, den
    /// der Server gerade abgelehnt hat und der deshalb erneuert werden muss.
    public func accessToken(rejected: String? = nil) async throws -> String {
        guard let account = activeAccount, account.isSignedIn else { throw CoachError.notSignedIn }
        guard account.planEnabled else { throw CoachError.planNotEnabled }
        if let token = account.accessToken, token != rejected, let expiry = account.expiry {
            let left = expiry.timeIntervalSinceNow
            let tooEarly = account.earliestRefresh.map { $0 > Date() } ?? false
            if left > 120 || (left > 5 && tooEarly) { return token }
        }
        guard let token = try await refresh(account).accessToken else { throw CoachError.sessionExpired }
        return token
    }

    private func refresh(_ account: ChatGPTAccount) async throws -> ChatGPTAccount {
        if let running = refreshes[account.clientID] { return try await running.value }
        // Eigener Task: bricht der Nutzer die Antwort ab, darf ein schon
        // verbrauchter Refresh-Token nicht ohne seinen Nachfolger zurückbleiben.
        let task = Task { try await self.performRefresh(account) }
        refreshes[account.clientID] = task
        defer { refreshes[account.clientID] = nil }
        return try await task.value
    }

    private func performRefresh(_ account: ChatGPTAccount) async throws -> ChatGPTAccount {
        guard let refreshToken = account.refreshToken else {
            throw try expire(account)
        }
        let (status, body, _) = try await post(ChatGPTOAuth.tokenURL, [
            ("grant_type", "refresh_token"),
            ("client_id", account.clientID),
            ("refresh_token", refreshToken),
            ("resource", ChatGPTOAuth.resource),
        ])
        if status == 200, body?["access_token"]?.stringValue != nil {
            var updated = account
            Self.apply(body, to: &updated)
            // Inzwischen gelöscht („Alle Daten löschen“)? Dann nichts zurückschreiben.
            guard let current = accounts.first(where: { $0.clientID == account.clientID }) else {
                await revoke(updated)
                throw CoachError.notSignedIn
            }
            // Oder neu angemeldet? Dann gelten die neueren Tokens.
            guard current.refreshToken == refreshToken else { return current }
            try store(updated, activate: false)
            return updated
        }
        let terminal: Set = [
            "invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
            "refresh_token_invalidated", "refresh_token_reused",
        ]
        let code = Self.errorCode(body)
        if let code, terminal.contains(code) { throw try expire(account) }
        // Netz- und Serverfehler: Zugang behalten und später erneut versuchen.
        throw CoachError.server(code ?? "HTTP \(status)")
    }

    private func expire(_ account: ChatGPTAccount) throws -> CoachError {
        var cleared = account
        cleared.clearTokens()
        if accounts.contains(where: { $0.clientID == account.clientID && $0.refreshToken == account.refreshToken }) {
            try store(cleared, activate: false)
        }
        return .sessionExpired
    }

    // MARK: - Abmelden

    /// Meldet ein Konto ab. `false`: lokal abgemeldet, aber OpenAI hat den
    /// Widerruf nicht bestätigt.
    @discardableResult
    public func signOut(_ clientID: String) async -> Bool {
        if let running = refreshes[clientID] { _ = try? await running.value }
        guard let account = accounts.first(where: { $0.clientID == clientID }) else { return true }
        let confirmed = await revoke(account)
        var cleared = account
        cleared.clearTokens()
        cleared.idToken = nil
        var copy = vault
        if let index = copy.accounts.firstIndex(where: { $0.clientID == clientID }) { copy.accounts[index] = cleared }
        if copy.active == clientID { copy.active = copy.accounts.first { $0.isSignedIn }?.clientID }
        vault = copy
        return confirmed
    }

    /// Löscht sofort alles vom Gerät und widerruft danach.
    @discardableResult
    public func wipe() async -> Bool {
        let removed = accounts
        secrets.delete(Self.vaultName)
        secrets.delete(Self.hostName)
        var confirmed = true
        for account in removed where refreshes[account.clientID] == nil {
            confirmed = await revoke(account) && confirmed
        }
        return confirmed
    }

    @discardableResult
    private func revoke(_ account: ChatGPTAccount) async -> Bool {
        guard let token = account.refreshToken else { return true }
        for wait in [1.0, 3, 0] {
            let result = try? await post(ChatGPTOAuth.revokeURL, [
                ("token", token),
                ("token_type_hint", "refresh_token"),
                ("client_id", account.clientID),
            ])
            if let status = result?.0 {
                if status == 200 { return true }
                if status < 500 { return false }
            }
            if wait > 0 { await pause(wait) }
        }
        return false
    }

    // MARK: - HTTP

    private func post(_ url: URL, _ fields: [(String, String)]) async throws -> (Int, JSONValue?, HTTPURLResponse?) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(ChatGPTOAuth.formEncode(fields).utf8)
        do {
            let (data, response) = try await session.data(for: request, delegate: NoRedirects.shared)
            let http = response as? HTTPURLResponse
            return (http?.statusCode ?? 0, JSONValue.parse(data), http)
        } catch {
            throw CoachError.from(error)
        }
    }

    /// `{"error": "code"}` nach OAuth oder `{"error": {"code": "…"}}`.
    private static func errorCode(_ body: JSONValue?) -> String? {
        let error = body?["error"]
        return (error?.stringValue ?? error?["code"]?.stringValue).map { String(CoachError.redacted($0).prefix(60)) }
    }
}
