import Foundation
import Security

/// „Mit ChatGPT anmelden“ für quelloffene, lokal laufende Apps, wie von OpenAI
/// dokumentiert: dynamische Registrierung, PKCE, Rücksprung auf 127.0.0.1.
/// https://developers.openai.com/siwc/token-sharing-open-source
public enum ChatGPTOAuth {
    public static let issuer = "https://auth.openai.com"
    public static let authorizeURL = "https://auth.openai.com/api/accounts/authorize"
    public static let tokenURL = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!
    public static let revokeURL = URL(string: "https://auth.openai.com/api/accounts/oauth/revoke")!
    public static let jwksURL = URL(string: "https://auth.openai.com/.well-known/jwks.json")!
    public static let resource = "https://api.openai.com/v1"
    /// Nur Einstieg für die erste Anmeldung, nie die gespeicherte Client-ID.
    public static let registrationClientID = "dynamic_agent_client"
    public static let agentName = "Pulse"
    public static let callbackPath = "/auth/callback"
    public static let planScope = "chatgpt.tokens.use.direct"
    public static let scopes = "openid profile email offline_access resource.invoke \(planScope)"

    /// Ein Anmeldeversuch mit eigenen Zufallswerten.
    public struct Attempt: Sendable {
        public let state: String
        public let nonce: String
        public let pkce: PKCE
        public let redirectURI: String
        /// nil = neue Registrierung
        public let account: ChatGPTAccount?

        public init(port: UInt16, account: ChatGPTAccount? = nil) {
            self.init(state: PKCE().verifier, nonce: PKCE().verifier, pkce: PKCE(), port: port, account: account)
        }

        public init(state: String, nonce: String, pkce: PKCE, port: UInt16, account: ChatGPTAccount? = nil) {
            self.state = state
            self.nonce = nonce
            self.pkce = pkce
            self.redirectURI = "http://127.0.0.1:\(port)\(ChatGPTOAuth.callbackPath)"
            self.account = account
        }
    }

    public static func authorizationURL(_ attempt: Attempt, hostID: String, forceConsent: Bool = false) -> URL {
        var fields = [
            ("client_id", attempt.account?.clientID ?? registrationClientID),
            ("ext_agent_host_id", hostID),
            ("response_type", "code"),
            ("redirect_uri", attempt.redirectURI),
            ("scope", scopes),
            ("resource", resource),
            ("state", attempt.state),
            ("nonce", attempt.nonce),
            ("code_challenge_method", "S256"),
            ("code_challenge", attempt.pkce.challenge),
        ]
        if let account = attempt.account {
            if let hint = account.idToken { fields.append(("id_token_hint", hint)) }
            if let email = account.email { fields.append(("login_hint", email)) }
        } else {
            fields.append(("agent_name_hint", agentName))
        }
        if forceConsent { fields.append(("prompt", "consent")) }
        return URL(string: authorizeURL + "?" + formEncode(fields))!
    }

    // MARK: - Callback

    public struct Callback: Equatable, Sendable {
        public let code: String
        public let clientID: String
    }

    /// Prüft den Rücksprung. `state` kommt zuerst: ohne passenden `state` gehört
    /// auch eine Fehlermeldung nicht zu diesem Versuch.
    public static func parseCallback(_ url: URL, attempt: Attempt) throws -> Callback {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? {
            let hits = items.filter { $0.name == name }
            return hits.count == 1 ? hits[0].value : nil
        }
        guard url.path == callbackPath, value("state") == attempt.state else {
            throw CoachError.signInFailed("state")
        }
        if items.contains(where: { $0.name == "iss" }), value("iss") != issuer {
            throw CoachError.signInFailed("issuer")
        }
        if let error = value("error") {
            if error == "access_denied" { throw CoachError.signInDeclined }
            throw CoachError.signInFailed(String(CoachError.redacted(error).prefix(60)))
        }
        guard let code = value("code"), !code.isEmpty else { throw CoachError.signInFailed("code") }

        let returned = value("client_id")
        if let account = attempt.account {
            guard returned == nil || returned == account.clientID else {
                throw CoachError.signInFailed("client_id")
            }
            return Callback(code: code, clientID: account.clientID)
        }
        guard let returned, !returned.isEmpty, returned != registrationClientID else {
            throw CoachError.signInFailed("client_id")
        }
        return Callback(code: code, clientID: returned)
    }

    // MARK: - Formularkodierung

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    /// Strenger als URLComponents, das „+“ stehen lässt.
    public static func formEncode(_ fields: [(String, String)]) -> String {
        fields.map { name, value in
            name + "=" + (value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "")
        }.joined(separator: "&")
    }
}

// MARK: - ID-Token

/// Geprüfte Angaben aus dem ID-Token.
public struct ChatGPTIdentity: Equatable, Sendable {
    public let subject: String
    public let email: String?
    public let name: String?
}

public enum IDTokenValidator {
    /// Prüft Signatur (RS256 gegen die veröffentlichten Schlüssel), Aussteller,
    /// Empfänger, Ablauf und Nonce. Erst danach gelten die Angaben.
    public static func validate(
        _ token: String,
        jwks: JSONValue,
        clientID: String,
        nonce: String,
        now: Date = Date(),
        tolerance: TimeInterval = 30
    ) throws -> ChatGPTIdentity {
        func fail(_ reason: String) -> CoachError { .signInFailed("ID token: \(reason)") }

        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3,
              let header = decodeBase64URL(parts[0]).flatMap({ JSONValue.parse($0) }),
              let claims = decodeBase64URL(parts[1]).flatMap({ JSONValue.parse($0) }),
              let signature = decodeBase64URL(parts[2]) else { throw fail("format") }

        // Das Verfahren ist festgelegt, der Token darf es nicht aussuchen.
        guard header["alg"]?.stringValue == "RS256", let kid = header["kid"]?.stringValue else { throw fail("alg") }
        guard let jwk = jwks["keys"]?.arrayValue?.first(where: { $0["kid"]?.stringValue == kid }),
              jwk["kty"]?.stringValue == "RSA",
              (jwk["alg"]?.stringValue ?? "RS256") == "RS256",
              (jwk["use"]?.stringValue ?? "sig") == "sig",
              let modulus = jwk["n"]?.stringValue.flatMap(decodeBase64URL),
              let exponent = jwk["e"]?.stringValue.flatMap(decodeBase64URL),
              let key = publicKey(modulus: modulus, exponent: exponent) else { throw fail("key") }

        let signed = Data((parts[0] + "." + parts[1]).utf8)
        guard SecKeyVerifySignature(
            key, .rsaSignatureMessagePKCS1v15SHA256, signed as CFData, signature as CFData, nil
        ) else { throw fail("signature") }

        guard claims["iss"]?.stringValue == ChatGPTOAuth.issuer else { throw fail("issuer") }
        let audience = claims["aud"]?.arrayValue?.compactMap(\.stringValue)
            ?? claims["aud"]?.stringValue.map { [$0] } ?? []
        guard audience.contains(clientID) else { throw fail("audience") }
        if audience.count > 1 || claims["azp"] != nil {
            guard claims["azp"]?.stringValue == clientID else { throw fail("audience") }
        }
        guard let expiry = claims["exp"]?.doubleValue, now.timeIntervalSince1970 < expiry + tolerance else {
            throw fail("expired")
        }
        guard let issued = claims["iat"]?.doubleValue, issued <= now.timeIntervalSince1970 + 300 else {
            throw fail("iat")
        }
        guard claims["nonce"]?.stringValue == nonce else { throw fail("nonce") }
        guard let subject = claims["sub"]?.stringValue, !subject.isEmpty else { throw fail("subject") }
        return ChatGPTIdentity(subject: subject, email: claims["email"]?.stringValue, name: claims["name"]?.stringValue)
    }

    public static func decodeBase64URL(_ text: String) -> Data? {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64)
    }

    /// Security erwartet den Schlüssel als PKCS#1: SEQUENCE { n, e }.
    static func publicKey(modulus: Data, exponent: Data) -> SecKey? {
        guard modulus.count >= 256 else { return nil } // mindestens RSA-2048
        func length(_ count: Int) -> [UInt8] {
            if count < 0x80 { return [UInt8(count)] }
            var bytes: [UInt8] = []
            var rest = count
            while rest > 0 {
                bytes.insert(UInt8(rest & 0xFF), at: 0)
                rest >>= 8
            }
            return [0x80 | UInt8(bytes.count)] + bytes
        }
        func integer(_ data: Data) -> [UInt8] {
            var bytes = Array(data.drop { $0 == 0 })
            if let first = bytes.first, first & 0x80 != 0 { bytes.insert(0, at: 0) }
            return [0x02] + length(bytes.count) + bytes
        }
        let body = integer(modulus) + integer(exponent)
        let der = Data([0x30] + length(body.count) + body)
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
        ]
        return SecKeyCreateWithData(der as CFData, attributes as CFDictionary, nil)
    }
}
