import Foundation
import Observation
import SwiftUI

/// Anbieter, Stimme, Schlüssel und Zustimmung für Gespräche.
@MainActor
@Observable
final class VoiceSettings {
    static let shared = VoiceSettings()

    private(set) var keys: Set<VoiceProvider> = []
    private(set) var consents: Set<VoiceProvider> = []
    private var voices: [VoiceProvider: String] = [:]
    var provider: VoiceProvider {
        didSet { defaults.set(provider.rawValue, forKey: "voice.provider") }
    }

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private let secrets = KeychainSecrets()

    private init() {
        provider = defaults.string(forKey: "voice.provider").flatMap(VoiceProvider.init(rawValue:)) ?? .openAI
        for item in VoiceProvider.allCases {
            if secrets.load(Self.account(item)) != nil { keys.insert(item) }
            if defaults.bool(forKey: "voice.consent.2." + item.rawValue) { consents.insert(item) }
            voices[item] = defaults.string(forKey: "voice.voice." + item.rawValue)
        }
        #if DEBUG
        if Self.testServer != nil { keys = Set(VoiceProvider.allCases) }
        #endif
    }

    #if DEBUG
    /// Nur in Testbauten: ein nachgestellter Anbieter auf dem Mac statt des echten.
    static let testServer = ProcessInfo.processInfo.environment["PULSE_VOICE_SERVER"].flatMap(URL.init(string:))
    #endif

    private static func account(_ provider: VoiceProvider) -> String { "voice-key-" + provider.rawValue }

    func voice(_ provider: VoiceProvider) -> String {
        voices[provider].flatMap { provider.voices.contains($0) ? $0 : nil } ?? provider.voices[0]
    }

    func select(voice: String, for provider: VoiceProvider) {
        voices[provider] = voice
        defaults.set(voice, forKey: "voice.voice." + provider.rawValue)
    }

    func key(_ provider: VoiceProvider) -> String? {
        #if DEBUG
        if Self.testServer != nil { return "test" }
        #endif
        return secrets.load(Self.account(provider)).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Prüft den Schlüssel beim Anbieter, bevor er im Schlüsselbund landet.
    func save(key text: String, for provider: VoiceProvider) async throws {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        try await VoiceKeyCheck.run(provider, key: key)
        guard secrets.save(Data(key.utf8), Self.account(provider)) else { throw VoiceError.server("Keychain") }
        keys.insert(provider)
        // Ein neuer Schlüssel kann zu einem anderen Konto gehören: neu bestätigen lassen.
        withdrawConsent(provider)
        self.provider = provider
    }

    func deleteKey(_ provider: VoiceProvider) {
        secrets.delete(Self.account(provider))
        keys.remove(provider)
    }

    func giveConsent(_ provider: VoiceProvider) {
        consents.insert(provider)
        defaults.set(true, forKey: "voice.consent.2." + provider.rawValue)
    }

    func revokeConsent() {
        VoiceProvider.allCases.forEach(withdrawConsent)
    }

    private func withdrawConsent(_ provider: VoiceProvider) {
        consents.remove(provider)
        defaults.removeObject(forKey: "voice.consent.2." + provider.rawValue)
    }

    /// Teil von „Alle Daten löschen“.
    func wipe() {
        VoiceProvider.allCases.forEach(deleteKey)
        revokeConsent()
    }
}

// MARK: - Einstellungen

struct VoiceSettingsSection: View {
    @Environment(AppModel.self) private var model
    /// Das Blatt hängt an der Seite: An einem Abschnitt einer Liste schließt es sie.
    @Binding var adding: VoiceProvider?

    var body: some View {
        @Bindable var settings = VoiceSettings.shared
        let provider = settings.provider
        Section {
            Picker(model.loc("Anbieter", "Provider"), selection: $settings.provider) {
                ForEach(VoiceProvider.allCases) { Text($0.name).tag($0) }
            }
            Picker(model.loc("Stimme", "Voice"), selection: Binding(get: { settings.voice(provider) }, set: { settings.select(voice: $0, for: provider) })) {
                ForEach(provider.voices, id: \.self) { Text($0.capitalized).tag($0) }
            }
            if settings.keys.contains(provider) {
                LabeledContent(model.loc("API-Schlüssel", "API key"), value: model.loc("Hinterlegt", "Saved"))
                Button(model.loc("Schlüssel ersetzen", "Replace key")) { adding = provider }
                Button(model.loc("Schlüssel löschen", "Delete key"), role: .destructive) { settings.deleteKey(provider) }
            } else {
                Button(model.loc("API-Schlüssel hinterlegen", "Add an API key")) { adding = provider }
            }
        } header: {
            Text(model.loc("Sprechen", "Voice"))
        } footer: {
            Text(provider == .openAI
                ? model.loc("GPT-Live hört zu und spricht über deinen OpenAI-Schlüssel, abgerechnet nach Minuten. Nachdenken, Nachschlagen und Eintragen übernimmt der Coach über deine ChatGPT-Anmeldung.", "GPT-Live listens and speaks using your OpenAI key, billed by the minute. Thinking, looking things up and logging are done by the coach through your ChatGPT sign-in.")
                : model.loc("Gemini Live hört zu, spricht und benutzt die Werkzeuge des Coachs selbst, alles über deinen Google-Schlüssel. Deine ChatGPT-Anmeldung wird dabei nicht gebraucht.", "Gemini Live listens, speaks and uses the coach's tools itself, all on your Google key. Your ChatGPT sign-in is not used for this."))
        }
    }
}

struct VoiceKeySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let provider: VoiceProvider
    @State private var key = ""
    @State private var error: VoiceError?
    @State private var checking = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField(model.loc("Schlüssel einfügen", "Paste your key"), text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .privacySensitive()
                    Link(model.loc("Schlüssel bei \(provider.company) erstellen", "Create a key at \(provider.company)"),
                         destination: URL(string: provider == .openAI ? "https://platform.openai.com/api-keys" : "https://aistudio.google.com/apikey")!)
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        if let error { Text(error.message(model.language, provider)).foregroundStyle(Theme.red) }
                        Text(model.loc("Der Schlüssel liegt nur im Schlüsselbund dieses iPhones und geht nur an \(provider.company). Gespräche werden über dein Konto dort abgerechnet; ein Ausgabenlimit für den Schlüssel ist eine gute Idee.", "The key is stored only in this iPhone's keychain and is sent only to \(provider.company). Conversations are billed to your account there; setting a spending limit on the key is a good idea."))
                        if provider == .gemini {
                            Text(model.loc("Nimm nur einen Schlüssel mit eingeschalteter Abrechnung. Bei kostenlosen Schlüsseln nutzt Google Inhalte, um seine Produkte zu verbessern, und dafür sind deine Gesundheitsdaten nicht da.", "Only use a key with billing turned on. With free keys, Google uses content to improve its products, and your health data is not meant for that."))
                        }
                    }
                }
                .themedRows()
            }
            .themedList()
            .navigationTitle(provider.company)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(model.loc("Abbrechen", "Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if checking {
                        ProgressView()
                    } else {
                        Button(model.loc("Prüfen & sichern", "Check & save"), action: save)
                            .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        checking = true
        error = nil
        Task {
            do {
                try await VoiceSettings.shared.save(key: key, for: provider)
                dismiss()
            } catch {
                self.error = error as? VoiceError ?? .disconnected
            }
            checking = false
        }
    }
}
