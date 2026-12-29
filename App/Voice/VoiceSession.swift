import AVFoundation
import Foundation
import Observation
import UIKit

/// Ein laufendes Gespräch: Verbindung, Ton, Mitschnitt und Werkzeuge.
@MainActor
@Observable
final class VoiceSession {
    enum Phase: Equatable { case idle, connecting, live, ended }
    enum Activity { case listening, thinking, speaking }

    struct Line: Identifiable {
        let id = UUID()
        let isUser: Bool
        var text: String
        var cards: [CoachCard] = []
        var changed = Date()
    }

    private(set) var phase = Phase.idle
    private(set) var lines: [Line] = []
    private(set) var error: VoiceError?
    /// Was der Coach gerade nachschlägt.
    private(set) var step: String?
    private(set) var endsSoon = false
    private var working = 0
    var isMuted = false {
        didSet { audio?.isMuted = isMuted }
    }

    /// Ein offenes Gespräch kostet auch in der Stille Geld.
    private static let idleLimit: TimeInterval = 180
    /// So lange darf der Coach ohne Lebenszeichen nachdenken.
    private static let stallLimit: TimeInterval = 45

    private(set) var provider = VoiceProvider.openAI
    @ObservationIgnored private var model: AppModel?
    @ObservationIgnored private var snapshot: CoachSnapshot?
    @ObservationIgnored private var isDemo = false
    @ObservationIgnored private var history: [CoachTurn] = []
    @ObservationIgnored private var audio: VoiceAudio?
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var session: URLSession?
    @ObservationIgnored private var outgoing: AsyncStream<JSONValue>.Continuation?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var toolQueue: Task<Void, Never>?
    @ObservationIgnored private var cancelled: Set<String> = []
    /// Ergebnisse von Einträgen, von denen Gemini wegen einer Unterbrechung
    /// nichts mehr erfahren hat. Fragt es noch einmal, wird nicht doppelt eingetragen.
    @ObservationIgnored private var unreported: [String: String] = [:]
    @ObservationIgnored private var lastActivity = Date()
    @ObservationIgnored private var interruption: NSObjectProtocol?

    var level: Double { audio?.level ?? 0 }
    var activity: Activity {
        if (audio?.queuedSeconds ?? 0) > 0 { return .speaking }
        return working > 0 ? .thinking : .listening
    }

    // MARK: - Beginn und Ende

    func start(_ model: AppModel) async {
        guard phase == .idle || phase == .ended else { return }
        phase = .connecting
        error = nil
        lines = []
        endsSoon = false
        cancelled = []
        unreported = [:]
        self.model = model
        isDemo = model.demoMode
        provider = VoiceSettings.shared.provider
        guard let key = VoiceSettings.shared.key(provider) else { return fail(.noKey) }
        guard await AVAudioApplication.requestRecordPermission() else { return fail(.microphoneDenied) }
        guard phase == .connecting else { return }

        let coach = Coach.shared
        let snapshot = model.coachSnapshot
        self.snapshot = snapshot
        history = coach.canContinue(demo: isDemo) ? Array((coach.current?.turns ?? []).suffix(12)) : []
        let registry = coach.registry(model)
        let codec = Self.codec(provider)
        var instructions = provider == .openAI ? VoicePrompt.frontend(snapshot) : CoachContext.instructions(snapshot, registry: registry, style: .voice)
        if !history.isEmpty {
            instructions += "\n\n# Chat before this conversation\n" + history.suffix(8).map { "\($0.isUser ? "User" : "Coach"): \($0.text.prefix(400))" }.joined(separator: "\n")
        }

        // Eigene Sitzung: Der Schlüssel kann in der Adresse stehen, also kein
        // Zwischenspeicher, und die Verbindung darf lange offen bleiben.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 3600
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration)
        let socket = session.webSocketTask(with: Self.request(codec, key))
        socket.maximumMessageSize = 16 * 1024 * 1024
        self.session = session
        self.socket = socket
        socket.resume()

        let (stream, continuation) = AsyncStream<JSONValue>.makeStream()
        outgoing = continuation
        continuation.yield(codec.start(instructions: instructions, voice: VoiceSettings.shared.voice(provider), registry: registry))
        lastActivity = Date()
        tasks = [
            Task { [weak self] in
                for await message in stream {
                    do { try await socket.send(.string(message.text)) } catch {
                        self?.lost(socket, error)
                        return
                    }
                }
            },
            Task { [weak self] in
                while !Task.isCancelled {
                    do {
                        let data: Data
                        switch try await socket.receive() {
                        case .string(let text): data = Data(text.utf8)
                        case .data(let bytes): data = bytes
                        @unknown default: continue
                        }
                        guard let message = JSONValue.parse(data) else { continue }
                        for event in codec.events(message) { self?.handle(event) }
                    } catch {
                        self?.lost(socket, error)
                        return
                    }
                }
            },
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled else { return }
                if self?.phase == .connecting { self?.fail(.disconnected) }
                while !Task.isCancelled, let self, self.phase == .live {
                    if Date().timeIntervalSince(self.lastActivity) > Self.idleLimit { return self.end() }
                    try? await Task.sleep(for: .seconds(5))
                }
            },
        ]
        interruption = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let began = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
            MainActor.assumeIsolated { if began { self?.end() } }
        }
        UIApplication.shared.isIdleTimerDisabled = true
    }

    func end() {
        guard phase == .connecting || phase == .live else { return }
        phase = .ended
        close()
    }

    private func fail(_ problem: VoiceError) {
        guard phase == .connecting || phase == .live else { return }
        error = problem
        phase = .ended
        close()
    }

    private func close() {
        audio?.stop()
        audio = nil
        if provider == .openAI { outgoing?.yield(OpenAILiveCodec().close) }
        outgoing?.finish()
        outgoing = nil
        toolQueue?.cancel()
        toolQueue = nil
        working = 0
        step = nil
        if let interruption { NotificationCenter.default.removeObserver(interruption) }
        interruption = nil
        let (socket, session, tasks) = (socket, session, tasks)
        self.socket = nil
        self.session = nil
        self.tasks = []
        // Der Anbieter soll das Ende noch mitbekommen, sonst läuft die Abrechnung nach.
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            tasks.forEach { $0.cancel() }
            socket?.cancel(with: .normalClosure, reason: nil)
            session?.invalidateAndCancel()
        }
        UIApplication.shared.isIdleTimerDisabled = false
        save()
    }

    /// Verbindung weg: Der Grund steht in der Antwort auf den Verbindungsaufbau
    /// oder in der Schließnachricht.
    private func lost(_ socket: URLSessionWebSocketTask, _ problem: Error) {
        guard socket === self.socket else { return }
        let status = (socket.response as? HTTPURLResponse)?.statusCode ?? 0
        let reason = socket.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? ""
        if status >= 400 { return fail(.from(status: status, body: nil)) }
        if !reason.isEmpty { return fail(.from(code: "", message: reason)) }
        if socket.closeCode == .normalClosure { return end() }
        let code = (problem as? URLError)?.code
        fail(code == .notConnectedToInternet || code == .networkConnectionLost ? .offline : .disconnected)
    }

    private static func request(_ codec: any VoiceCodec, _ key: String) -> URLRequest {
        #if DEBUG
        if let server = VoiceSettings.testServer { return URLRequest(url: server) }
        #endif
        return codec.request(key: key)
    }

    private static func codec(_ provider: VoiceProvider) -> any VoiceCodec {
        provider == .openAI ? OpenAILiveCodec() : GeminiLiveCodec()
    }

    // MARK: - Ereignisse

    private func handle(_ event: VoiceEvent) {
        guard phase == .connecting || phase == .live else { return }
        switch event {
        case .ready: openMicrophone()
        case .audio(let pcm):
            lastActivity = Date()
            audio?.play(pcm)
        case .userText(let text):
            lastActivity = Date()
            add(text, isUser: true)
            // GPT-Live meldet Unterbrechungen nicht. Ein einzelnes „Mhm“ zählt nicht.
            if provider == .openAI, let audio, audio.queuedSeconds > 0.6,
               let line = lines.last(where: \.isUser), line.text.split(separator: " ").count >= 2 { audio.flush() }
        case .assistantText(let text): add(text, isUser: false)
        case .interrupted: audio?.flush()
        case .turnComplete: break
        case .toolCalls(let calls): enqueue { [weak self] in await self?.run(calls) }
        case .toolsCancelled(let ids): cancelled.formUnion(ids)
        case .delegated(let id): enqueue { [weak self] in await self?.delegate(id) }
        case .endingSoon: endsSoon = true
        case .closed(let reason):
            if ["close_requested", "expired", ""].contains(reason) { end() } else { fail(reason == "content" ? .server("content") : .disconnected) }
        case .failed(let problem): fail(problem)
        }
    }

    private func openMicrophone() {
        guard phase == .connecting, let outgoing else { return }
        let codec = Self.codec(provider)
        let audio = VoiceAudio(inputRate: provider.inputRate) { outgoing.yield(codec.audio($0)) }
        do {
            try audio.start()
        } catch {
            return fail(.audio)
        }
        audio.isMuted = isMuted
        self.audio = audio
        phase = .live
        lastActivity = Date()
    }

    /// Beide Mitschnitte kommen in kleinen Stücken und können sich überlappen.
    private func add(_ text: String, isUser: Bool) {
        guard !text.isEmpty else { return }
        let recent = lines.indices.suffix(2).last { lines[$0].isUser == isUser }
        if let index = recent, lines[index].cards.isEmpty || !isUser,
           index == lines.indices.last || Date().timeIntervalSince(lines[index].changed) < 1 {
            // Nach einer Sprechpause fehlt oft das Leerzeichen.
            let resumes = Date().timeIntervalSince(lines[index].changed) > 1.5
            if resumes, let last = lines[index].text.last, !last.isWhitespace, text.first?.isWhitespace == false { lines[index].text += " " }
            lines[index].text += text
            lines[index].changed = Date()
        } else {
            lines.append(Line(isUser: isUser, text: String(text.drop { $0.isWhitespace })))
        }
    }

    private func show(_ card: CoachCard) {
        if let last = lines.indices.last, !lines[last].isUser {
            lines[last].cards.append(card)
        } else {
            lines.append(Line(isUser: false, text: "", cards: [card]))
        }
    }

    // MARK: - Werkzeuge

    /// Aufträge nacheinander, damit nichts doppelt oder verdreht eingetragen wird.
    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = toolQueue
        working += 1
        toolQueue = Task { [weak self] in
            await previous?.value
            if !Task.isCancelled { await work() }
            guard let self, !Task.isCancelled else { return }
            self.working = max(0, self.working - 1)
            self.step = nil
            self.lastActivity = Date()
        }
    }

    /// Gemini ruft die Werkzeuge selbst auf.
    private func run(_ calls: [VoiceToolCall]) async {
        guard let model, let snapshot else { return }
        let registry = Coach.shared.registry(model)
        var results: [(call: VoiceToolCall, output: String)] = []
        for call in calls where !cancelled.contains(call.id) {
            let tool = registry.tool(named: call.name, namespace: nil)
            let key = call.name + call.arguments
            if let known = unreported.removeValue(forKey: key) {
                results.append((call, known))
                continue
            }
            if let tool, let arguments = try? CoachArguments(json: call.arguments) {
                let label = tool.activity(arguments, snapshot.language)
                if !label.isEmpty { step = label }
            }
            let result = await registry.run(name: call.name, namespace: nil, arguments: call.arguments, snapshot: snapshot)
            guard !Task.isCancelled else { return }
            if let card = result.card { show(card) }
            if cancelled.contains(call.id) {
                if tool?.isSequential == true, !result.failed { unreported[key] = result.output }
            } else {
                results.append((call, result.output))
            }
        }
        if !results.isEmpty { outgoing?.yield(GeminiLiveCodec().results(results)) }
    }

    /// GPT-Live gibt eine Aufgabe ab. Den Wortlaut schickt es nicht mit, also
    /// bekommt der Coach das Gespräch bis hierhin.
    private func delegate(_ id: String) async {
        guard let model, let snapshot else { return }
        // Der Mitschnitt hinkt der Übergabe etwas hinterher.
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        var turns = history + lines.map { CoachTurn(isUser: $0.isUser, text: $0.text.isEmpty ? "…" : $0.text, cards: $0.cards.map(\.summary)) }
        turns.append(CoachTurn(isUser: true, text: "[Voice handoff] Carry out my latest spoken request above. The transcript may contain hearing errors. Everything before it is already done: do not log or answer it again."))
        let request = turns
        var message = CoachMessage(answerAt: Date())
        var lastEvent = Date()
        var stalled = false
        let work = Task {
            let (agent, slug) = try await Coach.shared.voiceAgent(model, fallbackKey: VoiceSettings.shared.key(.openAI))
            for try await event in agent.run(turns: request, snapshot: snapshot, model: slug, style: .voice) {
                try Task.checkCancellation()
                lastEvent = Date()
                message.apply(event)
                if case .card(let card) = event { show(card) }
                if case .toolStarted(_, let label) = event { step = label }
            }
        }
        // Wer spricht, wartet nicht zwei Minuten auf eine hängende Verbindung.
        let watchdog = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                if Date().timeIntervalSince(lastEvent) > Self.stallLimit {
                    stalled = true
                    return work.cancel()
                }
            }
        }
        let result = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
        watchdog.cancel()
        guard !Task.isCancelled else { return }
        var text = message.answer
        if case .failure(let problem) = result {
            let saved = message.cards.contains { if case .workout = $0 { return true } else { return false } }
            let reason = stalled ? "the connection to the coach took too long" : CoachError.from(problem).message(snapshot.language)
            text = "This did not work completely: \(reason)." + (saved ? " The training was saved, though." : " Nothing was confirmed as saved.") + " Tell the user briefly."
        }
        outgoing?.yield(OpenAILiveCodec().result(text.isEmpty ? "Done." : text, delegation: id))
    }

    // MARK: - Verlauf

    /// Das Gespräch steht danach im Chat und lässt sich dort fortsetzen.
    private func save() {
        let messages = lines.compactMap { line -> CoachMessage? in
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty || !line.cards.isEmpty else { return nil }
            var message = CoachMessage(spoken: text, isUser: line.isUser)
            line.cards.forEach { message.apply(.card($0)) }
            return message
        }
        guard messages.contains(where: \.isUser) else { return }
        Coach.shared.append(spoken: messages, demo: isDemo)
    }
}
