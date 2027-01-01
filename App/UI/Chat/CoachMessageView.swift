import SwiftUI
import UIKit

struct CoachMessageView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let message: CoachMessage
    let isLast: Bool
    /// Öffnet Konto und Modell.
    let openSettings: () -> Void
    @State private var copied = false
    @State private var showSteps = false
    private let coach = Coach.shared

    var body: some View {
        if message.isUser { question } else { answer }
    }

    private var question: some View {
        Text(message.answer)
            .foregroundStyle(Theme.textPrimary)
            .textSelection(.enabled)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.cardElevated))
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 44)
            .accessibilityLabel(model.loc("Du: ", "You: ") + message.answer)
    }

    private var answer: some View {
        VStack(alignment: .leading, spacing: 12) {
            if message.state != .streaming, steps.count > 2 {
                DisclosureGroup(isExpanded: $showSteps) {
                    VStack(alignment: .leading, spacing: 8) { ForEach(steps, id: \.self, content: step) }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 8)
                } label: {
                    Text(model.loc("\(steps.count) Schritte", "\(steps.count) steps"))
                        .font(.footnote)
                }
                .tint(Theme.textSecondary)
                .foregroundStyle(Theme.textSecondary)
                ForEach(Array(message.content.enumerated()), id: \.offset) { _, part in piece(part) }
            } else {
                ForEach(Array(message.parts.enumerated()), id: \.offset) { _, part in piece(part) }
            }
            if isThinking {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(model.loc("Denkt nach …", "Thinking…"))
                }
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
                .accessibilityElement(children: .combine)
            }
            if message.state == .stopped {
                Text(model.loc("Angehalten", "Stopped")).font(.footnote).foregroundStyle(Theme.textSecondary)
            }
            if let error = message.error { errorCard(error) }
            if message.state != .streaming { actions }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func piece(_ part: CoachMessage.Part) -> some View {
        switch part {
        case .text(let text):
            if !text.isEmpty { CoachMarkdownView(text: text).equatable() }
        case .tool: step(part)
        case .card(let card): CoachCardView(card: card).equatable()
        }
    }

    // MARK: - Schritte

    private var steps: [CoachMessage.Part] {
        message.parts.filter { if case .tool = $0 { return true } else { return false } }
    }

    private var isThinking: Bool {
        guard message.state == .streaming else { return false }
        switch message.parts.last {
        case .text(let text)?: return text.isEmpty
        case .tool(_, _, let state)?: return state != .running
        case .card?, nil: return true
        }
    }

    @ViewBuilder
    private func step(_ part: CoachMessage.Part) -> some View {
        if case .tool(_, let label, let state) = part {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: state == .failed ? "exclamationmark.circle" : state == .done ? "checkmark" : "magnifyingglass")
                    .imageScale(.small)
                    .accessibilityHidden(true)
                Text(label)
            }
            .font(.footnote)
            .foregroundStyle(Theme.textSecondary)
            .accessibilityElement(children: .combine)
            .accessibilityValue(state == .failed ? model.loc("nicht gelungen", "failed") : "")
        }
    }

    // MARK: - Aktionen

    private var actions: some View {
        HStack(spacing: 4) {
            if !message.answer.isEmpty {
                iconButton(copied ? "checkmark" : "doc.on.doc", copied ? model.loc("Kopiert", "Copied") : model.loc("Antwort kopieren", "Copy answer")) {
                    UIPasteboard.general.string = message.answer
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        copied = false
                    }
                }
            }
            if isLast, message.error == nil, coach.canContinue(demo: model.demoMode), coach.canRetry {
                iconButton("arrow.clockwise", model.loc("Neu beantworten", "Answer again")) { coach.retry(model: model) }
            }
        }
        .padding(.leading, -12)
    }

    private func iconButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
                .frame(minWidth: 44, minHeight: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func errorCard(_ error: CoachError) -> some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 12) {
                if error == .usageLimit {
                    Label { Text("ChatGPT") } icon: { ChatGPTLogo(size: 18) }.font(.subheadline.weight(.semibold))
                }
                Text(error.message(model.language)).font(.subheadline).foregroundStyle(Theme.textPrimary)
                if isLast {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { errorButtons(error) }
                        VStack(alignment: .leading, spacing: 10) { errorButtons(error) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func errorButtons(_ error: CoachError) -> some View {
        switch error.action {
        case .retry: EmptyView()
        case .manageUsage:
            Button(model.loc("Nutzung verwalten", "Manage usage")) { openURL(Coach.usageURL) }.buttonStyle(CoachPrimaryButton())
        case .signIn:
            ContinueWithChatGPTButton(accountID: coach.activeAccount?.id)
        case .enablePlan:
            ContinueWithChatGPTButton(accountID: coach.activeAccount?.id, forceConsent: true)
        case .settings:
            Button(model.loc("Konto und Modell", "Account and model"), action: openSettings).buttonStyle(CoachPrimaryButton())
        case .newChat:
            Button(model.loc("Neuer Chat", "New chat")) { coach.newChat() }.buttonStyle(CoachPrimaryButton())
        }
        if error.action != .newChat, coach.canRetry {
            Button(model.loc("Erneut versuchen", "Try again")) { coach.retry(model: model) }.buttonStyle(CoachSecondaryButton())
        }
    }
}

// MARK: - Knöpfe

/// Kräftiger Knopf in Graustufen, wie der Rest der App.
struct CoachPrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.bg)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(Capsule().fill(Theme.textPrimary.opacity(configuration.isPressed ? 0.7 : 1)))
            .opacity(isEnabled ? 1 : 0.4)
    }
}

struct CoachSecondaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(Capsule().fill(Theme.cardElevated.opacity(configuration.isPressed ? 0.6 : 1)))
    }
}
