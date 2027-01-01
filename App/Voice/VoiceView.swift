import SwiftUI

/// Gespräch mit dem Coach im Vollbild.
struct VoiceView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var session = VoiceSession()
    @State private var addingKey: VoiceProvider?
    /// Bestätigung, dass der Anbieter die Daten nicht zum Training nutzt; gilt je Anbieter.
    @State private var confirmedNoTraining: VoiceProvider?
    private let settings = VoiceSettings.shared

    private var provider: VoiceProvider { settings.provider }
    private var isReady: Bool { settings.keys.contains(provider) && settings.consents.contains(provider) }

    var body: some View {
        NavigationStack {
            Group {
                if isReady { conversation } else { setup }
            }
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle(provider.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: close) { Image(systemName: "xmark") }.accessibilityLabel(model.loc("Schließen", "Close"))
                }
                if model.demoMode {
                    ToolbarItem(placement: .topBarTrailing) { PillBadge(text: "Demo", color: Theme.yellow).fixedSize() }
                }
            }
            .tint(Theme.textPrimary)
        }
        .task(id: isReady) { if isReady { await session.start(model) } }
        .onChange(of: scenePhase) { _, phase in if phase == .background { session.end() } }
        .onDisappear { session.end() }
        .sheet(item: $addingKey) { VoiceKeySheet(provider: $0) }
    }

    private func close() {
        session.end()
        dismiss()
    }

    // MARK: - Einrichten

    private var setup: some View {
        @Bindable var settings = settings
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(model.loc("Mit dem Coach sprechen", "Talk to the coach")).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text(model.loc("Frag nach deinen Werten oder sag beim Training einfach an, was du geschafft hast.", "Ask about your metrics, or just call out what you did while you train."))
                    .foregroundStyle(Theme.textSecondary)
                Picker(model.loc("Anbieter", "Provider"), selection: $settings.provider) {
                    Text("GPT-Live").tag(VoiceProvider.openAI)
                    Text("Gemini Live").tag(VoiceProvider.gemini)
                }
                .pickerStyle(.segmented)
                point("mic", model.loc("Was gesendet wird", "What is sent"), provider == .openAI
                    ? model.loc("Solange das Gespräch offen ist, geht der Ton deines Mikrofons an OpenAI, dazu ein Überblick deiner Gesundheitsdaten der letzten vier Wochen und der bisherige Chat. Nachgeschlagene Daten laufen über den Coach, ebenfalls bei OpenAI.", "While the conversation is open, your microphone audio goes to OpenAI, along with an overview of your health data from the last four weeks and the chat so far. Data that gets looked up goes through the coach, also at OpenAI.")
                    : model.loc("Solange das Gespräch offen ist, geht der Ton deines Mikrofons an Google, dazu ein Überblick deiner Gesundheitsdaten der letzten vier Wochen, der bisherige Chat und alles, was für eine Antwort nachgeschlagen wird: auch Journal, Trainingstagebuch und, falls freigegeben, Termine.", "While the conversation is open, your microphone audio goes to Google, along with an overview of your health data from the last four weeks, the chat so far and anything looked up for an answer: including journal, training log and, if shared, calendar events."))
                point("brain", model.loc("Kein KI-Training", "No AI training"), provider == .openAI
                    ? model.loc("Deine Gesundheitsdaten sollen keine KI-Modelle trainieren. In deinem OpenAI-API-Konto darf das Teilen von Daten nicht eingeschaltet sein, und in ChatGPT muss „Das Modell für alle verbessern“ aus sein. Pulse kann das nicht selbst prüfen.", "Your health data should not train AI models. Data sharing must not be turned on in your OpenAI API account, and \u{201C}Improve the model for everyone\u{201D} must be off in ChatGPT. Pulse cannot check this itself.")
                    : model.loc("Deine Gesundheitsdaten sollen keine KI-Modelle trainieren. Nutze deshalb nur einen Gemini-Schlüssel mit eingeschalteter Abrechnung. Pulse kann das nicht selbst prüfen.", "Your health data should not train AI models. So only use a Gemini key with billing turned on. Pulse cannot check this itself."))
                point("creditcard", model.loc("Kosten", "Cost"), model.loc("\(provider.company) rechnet nach Gesprächsdauer über deinen API-Schlüssel ab. Nach drei Minuten Stille beendet Pulse das Gespräch.", "\(provider.company) bills your API key for the time you talk. Pulse ends the conversation after three minutes of silence."))
                point("text.bubble", model.loc("Danach", "Afterwards"), model.loc("Pulse speichert keinen Ton. Der Text des Gesprächs steht im Chat auf diesem iPhone.", "Pulse stores no audio. The text of the conversation is in the chat on this iPhone."))
            }
            .foregroundStyle(Theme.textPrimary)
            .padding(20)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 12) {
                if settings.keys.contains(provider) {
                    Toggle(provider == .openAI
                        ? model.loc("Training ist in meinen OpenAI-Konten aus", "Training is off in my OpenAI accounts")
                        : model.loc("Für meinen Gemini-Schlüssel ist die Abrechnung an", "Billing is on for my Gemini key"),
                        isOn: Binding(get: { confirmedNoTraining == provider }, set: { confirmedNoTraining = $0 ? provider : nil }))
                        .font(.subheadline)
                        .tint(Theme.teal)
                }
                Button {
                    if settings.keys.contains(provider) { settings.giveConsent(provider) } else { addingKey = provider }
                } label: {
                    Text(settings.keys.contains(provider) ? model.loc("Zustimmen und sprechen", "Agree and talk") : model.loc("API-Schlüssel hinterlegen", "Add an API key"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(CoachPrimaryButton())
                .disabled(settings.keys.contains(provider) && confirmedNoTraining != provider)
            }
            .padding(20)
            .background(Theme.bg)
        }
    }

    private func point(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.title3).foregroundStyle(Theme.textSecondary).frame(width: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(Theme.textSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Gespräch

    private var conversation: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(session.lines) { line in
                            VStack(alignment: .leading, spacing: 12) {
                                if !line.text.isEmpty {
                                    Text(line.text)
                                        .font(line.isUser ? .subheadline : .title3)
                                        .foregroundStyle(line.isUser ? Theme.textSecondary : Theme.textPrimary)
                                        .accessibilityLabel((line.isUser ? model.loc("Du: ", "You: ") : "Coach: ") + line.text)
                                }
                                ForEach(Array(line.cards.enumerated()), id: \.offset) { _, card in CoachCardView(card: card).equatable() }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Color.clear.frame(height: 1).id("end").accessibilityHidden(true)
                    }
                    .padding(20)
                }
                .onChange(of: session.lines.last?.text) { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: session.lines.reduce(0) { $0 + $1.cards.count }) { withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo("end", anchor: .bottom) } }
            }
            controls
        }
    }

    private var controls: some View {
        VStack(spacing: 16) {
            if session.phase == .ended {
                if let error = session.error {
                    Text(error.message(model.language, session.provider)).font(.subheadline).foregroundStyle(Theme.red).multilineTextAlignment(.center)
                } else {
                    Text(model.loc("Gespräch beendet. Der Text steht im Chat.", "Conversation ended. The text is in the chat.")).font(.subheadline).foregroundStyle(Theme.textSecondary)
                }
                HStack(spacing: 12) {
                    switch session.error {
                    case .noKey?, .invalidKey?:
                        Button(model.loc("Schlüssel ändern", "Change key")) { addingKey = session.provider }.buttonStyle(CoachSecondaryButton())
                    case .microphoneDenied?:
                        Button(model.loc("iOS-Einstellungen", "iOS Settings")) { openURL(URL(string: UIApplication.openSettingsURLString)!) }.buttonStyle(CoachSecondaryButton())
                    default: EmptyView()
                    }
                    Button(model.loc("Neu verbinden", "Reconnect")) { Task { await session.start(model) } }.buttonStyle(CoachPrimaryButton())
                }
            } else {
                TimelineView(.animation(minimumInterval: 1 / 30)) { _ in
                    VStack(spacing: 14) {
                        VoiceOrb(level: session.level, activity: session.activity, isLive: session.phase == .live, still: reduceMotion)
                        Text(status).font(.footnote).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    }
                }
                HStack(spacing: 28) {
                    round(session.isMuted ? "mic.slash.fill" : "mic.fill", session.isMuted ? model.loc("Mikrofon einschalten", "Unmute") : model.loc("Stummschalten", "Mute"),
                          fill: session.isMuted ? Theme.textPrimary : Theme.cardElevated, tint: session.isMuted ? Theme.bg : Theme.textPrimary) { session.isMuted.toggle() }
                    round("phone.down.fill", model.loc("Gespräch beenden", "End conversation"), fill: Theme.red, tint: .white) { session.end() }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity)
        .background(Theme.bg)
        .overlay(alignment: .top) { Rectangle().fill(Theme.stroke).frame(height: 0.5) }
    }

    private var status: String {
        if session.phase == .connecting { return model.loc("Verbindet …", "Connecting…") }
        if session.endsSoon { return model.loc("Der Anbieter beendet das Gespräch gleich", "The provider will end this soon") }
        if let step = session.step { return step }
        switch session.activity {
        case .speaking: return model.loc("Spricht, du kannst unterbrechen", "Speaking, you can interrupt")
        case .thinking: return model.loc("Sieht nach …", "Looking it up…")
        case .listening: return session.isMuted ? model.loc("Mikrofon aus", "Microphone off") : model.loc("Hört zu", "Listening")
        }
    }

    private func round(_ symbol: String, _ label: String, fill: Color, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.title3).foregroundStyle(tint).frame(width: 60, height: 60).background(Circle().fill(fill))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Balken, die mit der Stimme ausschlagen.
private struct VoiceOrb: View {
    let level: Double
    let activity: VoiceSession.Activity
    let isLive: Bool
    let still: Bool

    var body: some View {
        let time = still ? 0 : Date.timeIntervalSinceReferenceDate
        HStack(spacing: 6) {
            ForEach(0..<7, id: \.self) { index in
                let centre = 1 - abs(Double(index) - 3) / 4.5
                let wave = 0.65 + 0.35 * sin(time * 7 + Double(index) * 1.3)
                let height = activity == .thinking && !still
                    ? 10 + 12 * max(0, sin(time * 4 - Double(index) * 0.7))
                    : 8 + 48 * level * centre * wave
                Capsule().fill(color.opacity(isLive ? 1 : 0.35)).frame(width: 7, height: height)
            }
        }
        .frame(height: 60)
        .accessibilityHidden(true)
    }

    private var color: Color {
        switch activity {
        case .speaking: return Theme.teal
        case .thinking: return Theme.sleepPurple
        case .listening: return Theme.textPrimary
        }
    }
}
