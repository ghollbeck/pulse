import SwiftUI

// MARK: - Einstieg

private struct CoachEntry: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var isOpen = false

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { isOpen = true } label: {
                        Label("Coach", systemImage: "bubble.left.and.text.bubble.right.fill")
                            .labelStyle(.titleAndIcon)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.textPrimary)
                    }
                    .accessibilityHint(model.loc("Öffnet den Chat über deine Daten", "Opens the chat about your data"))
                }
            }
            .fullScreenCover(isPresented: $isOpen) { CoachView() }
    }
}

extension View {
    /// Knopf „Coach“ in der Leiste, öffnet den Chat im Vollbild.
    func coachEntry() -> some View { modifier(CoachEntry()) }
}

// MARK: - Chat

struct CoachView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var showHistory = false
    @State private var showSettings = false
    @State private var showVoice = false
    private let coach = Coach.shared

    private var consented: Bool { coach.hasConsent(demo: model.demoMode) }

    var body: some View {
        NavigationStack {
            Group {
                if !coach.isLoaded {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if !consented {
                    CoachConsentView()
                } else if !coach.isReady, coach.current == nil {
                    CoachConnectView()
                } else {
                    CoachChat(openSettings: { showSettings = true }, openVoice: { showVoice = true })
                }
            }
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle("Coach")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel(model.loc("Schließen", "Close"))
                }
                if model.demoMode {
                    ToolbarItem(placement: .topBarLeading) { PillBadge(text: "Demo", color: Theme.yellow).fixedSize() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if coach.isLoaded, consented {
                        Button { coach.newChat() } label: { Image(systemName: "square.and.pencil") }
                            .accessibilityLabel(model.loc("Neuer Chat", "New chat"))
                            .disabled(coach.current == nil)
                    }
                    Menu {
                        Button { showHistory = true } label: { Label(model.loc("Frühere Chats", "Past chats"), systemImage: "clock") }
                            .disabled(coach.conversations.isEmpty)
                        Button { showSettings = true } label: { Label(model.loc("Konto und Modell", "Account and model"), systemImage: "gearshape") }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel(model.loc("Weitere Optionen", "More options"))
                }
            }
            .tint(Theme.textPrimary)
        }
        .task { await coach.load() }
        .sheet(isPresented: $showHistory) { CoachHistoryView() }
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                CoachSettingsView().toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(model.loc("Fertig", "Done")) { showSettings = false }
                    }
                }
            }
        }
        .fullScreenCover(isPresented: $showVoice) { VoiceView() }
        .planWelcome(model, active: !showSettings)
    }
}

private struct CoachChat: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let openSettings: () -> Void
    let openVoice: () -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool
    /// Der Text läuft unten mit, bis der Nutzer selbst nach oben scrollt.
    @State private var follows = true
    @State private var atBottom = true
    private let coach = Coach.shared
    private static let bottom = "bottom"

    private var messages: [CoachMessage] { coach.current?.messages ?? [] }

    var body: some View {
        GeometryReader { area in
            ScrollViewReader { proxy in
                ScrollView {
                    Group {
                        if messages.isEmpty { start } else { conversation }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    Color.clear.frame(height: 1).id(Self.bottom)
                        .background(GeometryReader { marker in
                            Color.clear.preference(key: BottomKey.self, value: marker.frame(in: .named("coach")).minY)
                        })
                        .accessibilityHidden(true)
                }
                .coordinateSpace(name: "coach")
                .scrollDismissesKeyboard(.interactively)
                .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { if $0.translation.height > 0 { follows = false } })
                .onPreferenceChange(BottomKey.self) { position in
                    let reached = position < area.size.height + 40
                    if reached != atBottom { atBottom = reached }
                    if reached, !follows { follows = true }
                }
                .onChange(of: messages.last) { if follows { proxy.scrollTo(Self.bottom, anchor: .bottom) } }
                .onChange(of: messages.count) { follows = true; scroll(proxy) }
                .onChange(of: coach.current?.id) { proxy.scrollTo(Self.bottom, anchor: .bottom) }
                .onChange(of: focused) { if focused, atBottom { scroll(proxy) } }
                .onAppear { if !messages.isEmpty { proxy.scrollTo(Self.bottom, anchor: .bottom) } }
                .overlay(alignment: .bottom) {
                    if !atBottom, !messages.isEmpty {
                        Button { follows = true; scroll(proxy) } label: {
                            Image(systemName: "arrow.down")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.textPrimary)
                                .frame(width: 40, height: 40)
                                .background(Circle().fill(Theme.card).strokeBorder(Theme.stroke, lineWidth: 0.5))
                                .frame(width: 44, height: 44)
                        }
                        .padding(.bottom, 8)
                        .accessibilityLabel(model.loc("Zum Ende", "Scroll to end"))
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .onChange(of: coach.returnedDraft) { _, text in
            guard let text else { return }
            draft = [text, draft].filter { !$0.isEmpty }.joined(separator: "\n")
            coach.returnedDraft = nil
        }
        .onChange(of: coach.isAnswering) { _, answering in
            guard !answering, let last = messages.last, !last.isUser else { return }
            let text = last.error?.message(model.language) ?? String(ChatMarkdown.inline(last.answer).characters)
            AccessibilityNotification.Announcement(text).post()
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { proxy.scrollTo(Self.bottom, anchor: .bottom) }
    }

    // MARK: - Inhalt

    private var conversation: some View {
        LazyVStack(alignment: .leading, spacing: 22) {
            if coach.current?.isDemo == true {
                Text(model.loc("Dieser Chat nutzt erzeugte Demo-Daten.", "This chat uses generated demo data."))
                    .font(.footnote).foregroundStyle(Theme.textSecondary)
            }
            ForEach(messages) { message in
                CoachMessageView(message: message, isLast: message.id == messages.last?.id, openSettings: openSettings)
            }
        }
    }

    private var start: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.loc("Was möchtest du wissen?", "What would you like to know?"))
                .font(.title2.bold())
                .foregroundStyle(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 24)
            Text(model.loc("Frag nach deinen Werten oder erzähl, was du trainiert hast: Der Coach trägt es ein. Er ist eine KI und kein Arzt.", "Ask about your metrics or say what you trained, and the coach logs it. It is an AI, not a doctor."))
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
                .padding(.bottom, 10)
            ForEach(CoachSuggestions.make(model.coachSnapshot)) { suggestion in
                Button {
                    if suggestion.isTemplate { draft = suggestion.text; focused = true } else { send(suggestion.text) }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: suggestion.symbol)
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: 24)
                            .accessibilityHidden(true)
                        Text(suggestion.text)
                            .font(.subheadline)
                            .foregroundStyle(Theme.textPrimary)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(14)
                    .frame(minHeight: 48)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Theme.card).strokeBorder(Theme.stroke, lineWidth: 0.5)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Eingabe

    @ViewBuilder
    private var footer: some View {
        VStack(spacing: 8) {
            if !coach.canContinue(demo: model.demoMode) {
                Text(coach.current?.isDemo == true
                    ? model.loc("Dieser Chat gehört zu den Demo-Daten und läuft nicht mit deinen echten weiter.", "This chat belongs to the demo data and does not continue with your real data.")
                    : model.loc("Dieser Chat gehört zu deinen echten Daten und läuft nicht mit Demo-Daten weiter.", "This chat belongs to your real data and does not continue with demo data."))
                    .font(.footnote).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
                Button(model.loc("Neuer Chat", "New chat")) { coach.newChat() }.buttonStyle(CoachPrimaryButton())
            } else if !coach.isReady {
                ContinueWithChatGPTButton(accountID: coach.activeAccount?.id, forceConsent: coach.activeAccount?.isSignedIn == true, fullWidth: true)
                if let error = coach.signInError {
                    Text(error.message(model.language)).font(.footnote).foregroundStyle(Theme.red)
                }
            } else {
                if !coach.queued.isEmpty { queue }
                composer
                billing
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Theme.bg)
        .overlay(alignment: .top) { Rectangle().fill(Theme.stroke).frame(height: 0.5) }
    }

    private var canSend: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Mit Text im Feld wird gesendet, auch während der Coach noch arbeitet.
    private var stops: Bool { coach.isAnswering && !canSend }

    private var queue: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(coach.queued.enumerated()), id: \.offset) { _, text in
                Label(text, systemImage: "arrow.turn.down.right").lineLimit(1)
            }
        }
        .font(.footnote)
        .foregroundStyle(Theme.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel(model.loc("Wird gleich beantwortet: ", "Up next: ") + coach.queued.joined(separator: ", "))
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 4) {
            TextField(model.loc("Frag deinen Coach", "Ask your coach"), text: $draft, axis: .vertical)
                .lineLimit(1...6)
                .focused($focused)
                .foregroundStyle(Theme.textPrimary)
                .padding(.vertical, 12)
                .padding(.leading, 16)
            if !canSend, !coach.isAnswering {
                Button(action: openVoice) {
                    Image(systemName: "waveform")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .frame(width: 44, height: 46)
                }
                .accessibilityLabel(model.loc("Mit dem Coach sprechen", "Talk to the coach"))
            }
            Button {
                if stops { coach.stop() } else { send(draft) }
            } label: {
                Image(systemName: stops ? "stop.fill" : "arrow.up")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.bg)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Theme.textPrimary.opacity(stops || canSend ? 1 : 0.3)))
                    .frame(width: 46, height: 46)
            }
            .disabled(!stops && !canSend)
            .accessibilityLabel(stops ? model.loc("Antwort anhalten", "Stop answer") : model.loc("Senden", "Send"))
        }
        .background(
            RoundedRectangle(cornerRadius: 23, style: .continuous)
                .fill(Theme.card).strokeBorder(Theme.stroke, lineWidth: 0.5)
        )
    }

    /// Womit gerade bezahlt wird, neben der Modellwahl.
    private var billing: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { modelMenu; Spacer(minLength: 0); plan }
            VStack(alignment: .leading, spacing: 4) { modelMenu; plan }
        }
        .font(.caption)
        .foregroundStyle(Theme.textSecondary)
    }

    @ViewBuilder
    private var modelMenu: some View {
        if let selected = coach.selectedModel {
            Menu {
                Picker(model.loc("Modell", "Model"), selection: Binding(get: { selected.slug }, set: { coach.select(model: $0) })) {
                    ForEach(coach.models) { Text($0.name).tag($0.slug) }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(selected.name)
                    Image(systemName: "chevron.up.chevron.down").imageScale(.small)
                }
                .frame(minHeight: 28)
            }
            .disabled(coach.isAnswering)
            .accessibilityLabel(model.loc("Modell: \(selected.name)", "Model: \(selected.name)"))
        }
    }

    @ViewBuilder
    private var plan: some View {
        if coach.provider == .chatGPT {
            HStack(spacing: 5) {
                ChatGPTLogo(size: 13)
                Text(model.loc("Nutzt ChatGPT-Tarif", "Using ChatGPT plan"))
                Link(model.loc("Verwalten", "Manage usage"), destination: Coach.usageURL)
                    .underline()
                    .foregroundStyle(Theme.textPrimary)
            }
        } else {
            Text(model.loc("Nutzt deinen API-Schlüssel", "Using your API key"))
        }
    }

    private func send(_ text: String) {
        guard coach.isReady else { return }
        draft = ""
        focused = false
        coach.send(text, model: model)
    }
}

private struct BottomKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

// MARK: - Frühere Chats

private struct CoachHistoryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    private let coach = Coach.shared

    var body: some View {
        NavigationStack {
            List {
                ForEach(coach.conversations) { conversation in
                    Button {
                        coach.open(conversation)
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(conversation.title).foregroundStyle(Theme.textPrimary).lineLimit(2)
                                Text(Fmt.relative(conversation.updatedAt)).font(.caption).foregroundStyle(Theme.textSecondary)
                            }
                            Spacer()
                            if conversation.isDemo { PillBadge(text: "Demo", color: Theme.yellow).fixedSize() }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .swipeActions {
                        Button(model.loc("Löschen", "Delete"), role: .destructive) { coach.delete(conversation.id) }
                    }
                }
                .themedRows()
            }
            .themedList()
            .overlay {
                if coach.conversations.isEmpty { EmptyDataHint(text: model.loc("Noch keine Chats.", "No chats yet.")) }
            }
            .navigationTitle(model.loc("Frühere Chats", "Past chats"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.loc("Fertig", "Done")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
