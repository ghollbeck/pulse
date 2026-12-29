import AVFoundation

/// Mikrofon und Wiedergabe für ein Gespräch, mit Echounterdrückung, damit sich
/// der Coach über den Lautsprecher nicht selbst hört.
final class VoiceAudio: @unchecked Sendable {
    /// PCM, 16 Bit, mono, in der gewünschten Rate. Kommt vom Audio-Thread.
    private let onInput: @Sendable (Data) -> Void
    private let inputRate: Double

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: VoiceProvider.outputRate, channels: 1, interleaved: false)!
    private var observer: NSObjectProtocol?

    private let lock = NSLock()
    private var queued = 0.0
    private var generation = 0
    private var inputLevel: Float = 0
    private var outputLevel: Float = 0
    private var muted = false

    init(inputRate: Double, onInput: @escaping @Sendable (Data) -> Void) {
        self.inputRate = inputRate
        self.onInput = onInput
    }

    var isMuted: Bool {
        get { lock.withLock { muted } }
        set { lock.withLock { muted = newValue } }
    }

    /// Sekunden, die noch abzuspielen sind.
    var queuedSeconds: Double { lock.withLock { queued } }
    /// Lautstärke 0 bis 1 von dem, der gerade spricht.
    var level: Double { lock.withLock { Double(queued > 0 ? outputLevel : muted ? 0 : inputLevel) } }

    // MARK: - Ablauf

    @MainActor
    func start() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)
        try engine.inputNode.setVoiceProcessingEnabled(true)
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: output)
        try run()
        // Andere Kopfhörer: iOS hält die Engine an, das Format kann sich ändern.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.flush()
                try? self.run()
            }
        }
    }

    @MainActor
    private func run() throws {
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: inputRate, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: format, to: target) else { throw VoiceError.audio }
        // Mit Echounterdrückung kommen mehrere Kanäle, die Stimme liegt im ersten.
        converter.channelMap = [0]
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            self?.capture(buffer, converter, target)
        }
        engine.prepare()
        try engine.start()
        player.play()
    }

    @MainActor
    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine.inputNode.removeTap(onBus: 0)
        player.stop()
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func capture(_ buffer: AVAudioPCMBuffer, _ converter: AVAudioConverter, _ target: AVAudioFormat) {
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate / buffer.format.sampleRate) + 32
        guard let result = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var used = false
        converter.convert(to: result, error: nil) { _, status in
            status.pointee = used ? .noDataNow : .haveData
            defer { used = true }
            return used ? nil : buffer
        }
        guard result.frameLength > 0, let samples = result.int16ChannelData?[0] else { return }
        let count = Int(result.frameLength)
        var sum: Float = 0
        for index in 0..<count { let value = Float(samples[index]) / 32768; sum += value * value }
        let silent = lock.withLock { () -> Bool in
            inputLevel = Self.loudness(sum, count)
            return muted
        }
        // Stumm geht Stille hinaus, sonst beendet der Anbieter die Sitzung.
        onInput(silent ? Data(count: count * 2) : Data(bytes: samples, count: count * 2))
    }

    private static func loudness(_ sum: Float, _ count: Int) -> Float { min(1, (sum / Float(max(count, 1))).squareRoot() * 5) }

    // MARK: - Wiedergabe

    @MainActor
    func play(_ pcm: Data) {
        let count = pcm.count / 2
        guard count > 0, engine.isRunning, let buffer = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(count)),
              let samples = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(count)
        var sum: Float = 0
        pcm.withUnsafeBytes { raw in
            for index in 0..<count {
                let value = Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))) / 32768
                samples[index] = value
                sum += value * value
            }
        }
        let seconds = Double(count) / output.sampleRate
        let current = lock.withLock { () -> Int in
            queued += seconds
            return generation
        }
        let level = Self.loudness(sum, count)
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            self.lock.withLock {
                guard self.generation == current else { return }
                self.queued = max(0, self.queued - seconds)
                self.outputLevel = level
                if self.queued < 0.005 { self.queued = 0 }
            }
        }
        if !player.isPlaying { player.play() }
    }

    /// Verwirft alles, was noch nicht zu hören war.
    @MainActor
    func flush() {
        lock.withLock {
            generation += 1
            queued = 0
        }
        player.stop()
        if engine.isRunning { player.play() }
    }
}
