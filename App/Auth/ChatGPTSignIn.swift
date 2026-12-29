import AuthenticationServices
import UIKit

/// Zeigt die ChatGPT-Anmeldung im Systembrowser und nimmt den Rücksprung auf
/// 127.0.0.1 entgegen. Die Seite schließt sich, sobald er eintrifft.
@MainActor
final class ChatGPTSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var continuation: CheckedContinuation<URL, Error>?
    private var session: ASWebAuthenticationSession?

    /// Meldet an und gibt das gespeicherte Konto zurück. `account` = erneute
    /// Anmeldung bei einer bestehenden Registrierung. Wirft
    /// `CancellationError`, wenn der Nutzer die Seite schließt.
    func run(auth: ChatGPTAuth, account: ChatGPTAccount?, forceConsent: Bool, language: PulseLanguage) async throws -> ChatGPTAccount {
        let state = PKCE().verifier, nonce = PKCE().verifier, pkce = PKCE()
        let server = LoopbackServer(page: Self.page(language))
        do {
            try await server.start { [weak self] url in
                // Fremde Aufrufe ohne passenden state ignorieren und weiter warten.
                let probe = ChatGPTOAuth.Attempt(state: state, nonce: nonce, pkce: pkce, port: 0, account: account)
                do {
                    _ = try ChatGPTOAuth.parseCallback(url, attempt: probe)
                } catch CoachError.signInFailed("state") {
                    return false
                } catch { /* gehört zu uns, wird unten ausgewertet */ }
                Task { @MainActor in self?.settle(.success(url)) }
                return true
            }
        } catch {
            throw CoachError.signInFailed("127.0.0.1")
        }

        // Kurz in Mail oder Passwort-App wechseln darf den Server nicht beenden.
        var background = UIBackgroundTaskIdentifier.invalid
        background = UIApplication.shared.beginBackgroundTask(withName: "pulse.chatgpt") {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
        let watcher = Task {
            for await _ in NotificationCenter.default.notifications(named: UIApplication.willEnterForegroundNotification) {
                await server.restart()
            }
        }
        defer {
            watcher.cancel()
            server.stop()
            if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
        }

        let attempt = ChatGPTOAuth.Attempt(state: state, nonce: nonce, pkce: pkce, port: server.port, account: account)
        let url = ChatGPTOAuth.authorizationURL(attempt, hostID: await auth.hostID(), forceConsent: forceConsent)
        let callback = try await present(url)
        return try await auth.finish(ChatGPTOAuth.parseCallback(callback, attempt: attempt), attempt: attempt)
    }

    private func present(_ url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            // Kein Callback-Schema: der Rücksprung kommt über den Loopback-Server.
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: nil) { [weak self] _, error in
                let cancelled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                Task { @MainActor in
                    self?.settle(.failure(cancelled ? CancellationError() : CoachError.signInFailed("Browser")))
                }
            }
            session.presentationContextProvider = self
            self.session = session
            if !session.start() { settle(.failure(CoachError.signInFailed("Browser"))) }
        }
    }

    /// Nur das erste Ergebnis zählt: `cancel()` löst selbst noch „abgebrochen“ aus.
    private func settle(_ result: Result<URL, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        session?.cancel()
        session = nil
        continuation.resume(with: result)
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first { $0.isKeyWindow } ?? ASPresentationAnchor()
        }
    }

    private static func page(_ language: PulseLanguage) -> String {
        let text = language == .de ? "Du kannst zu Pulse zurückkehren." : "You can return to Pulse."
        return """
        <!doctype html><html lang="\(language.rawValue)"><meta charset="utf-8"><meta name="viewport" content="width=device-width">\
        <title>Pulse</title><style>:root{color-scheme:light dark}body{font:17px -apple-system;text-align:center;margin-top:30vh}</style>\
        <p>\(text)</p></html>
        """
    }
}
