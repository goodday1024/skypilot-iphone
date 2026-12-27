import AVFoundation
import Foundation

/// Always-on voice steering while a task runs, plus idle wake-word-free commands in 「待命」.
///
/// Qwen streams speech events to PhoneAgent as audio arrives. File-based providers
/// use local voice activity detection and deliver one final transcript per utterance.
@MainActor
final class BackgroundVoiceListener: ObservableObject {
    static let shared = BackgroundVoiceListener()

    @Published private(set) var isListening = false
    @Published private(set) var isTranscribing = false
    @Published private(set) var lastError: String?
    @Published private(set) var lastHeard: String?
    @Published private(set) var partialTranscript = ""
    private var micOnset = VoiceOnset()
    private var speechWatchdog: Task<Void, Never>?

    private var engine = AVAudioEngine()
    private var wantsToListen = false
    private var generation = 0
    private var startTask: Task<Void, Never>?
    private var uploadTask: Task<Void, Never>?
    private var realtimeSession: QwenRealtimeSession?
    private var reconnectTask: Task<Void, Never>?
    private var uploadToken: UUID?
    private var pendingWAV: [Data] = []
    private var tapInstalled = false

    private var speechActive = false
    private var speechPCM = Data()
    private var preRoll = Data()
    private var speechDuration: Double = 0
    private var silenceDuration: Double = 0
    private var hotChunks = 0
    private var noiseFloor: Float = 0.08
    private var audioChunks = 0
    private var audioMaxLevel: Float = 0

    private let sampleRate = 16_000.0
    private let maxPreRollSeconds = 0.50
    private let maxUtteranceSeconds = 25.0
    private let endSilenceSeconds = 0.85
    private let minSpeechSeconds = 0.55

    private init() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleInterruption),
            name: AVAudioSession.interruptionNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleMediaServicesReset),
            name: AVAudioSession.mediaServicesWereResetNotification, object: nil
        )
    }

    /// Starts listening if the setting is enabled and a transcription provider is configured.
    /// PhoneAgent starts it both for a task and for 「待命」; safe to call repeatedly.
    func start() {
        // Deterministic device-control scripts are not a user conversation.
        if UserDefaults.standard.bool(forKey: "disableBackgroundListening") {
            AgentTrace.log("listener: start skipped (disableBackgroundListening)")
            return
        }
        if !LLMSettings.shared.backgroundListeningEnabled || LLMSettings.shared.voiceConfig == nil
            || isListening || startTask != nil {
            AgentTrace.log("listener: start skipped bg=\(LLMSettings.shared.backgroundListeningEnabled) voice=\(LLMSettings.shared.voiceConfig != nil) listening=\(isListening) pending=\(startTask != nil)")
            return
        }
        AgentTrace.log("listener: start requested")
        wantsToListen = true
        generation += 1
        let startedGeneration = generation
        startTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let granted = await AVAudioApplication.requestRecordPermission()
            guard self.wantsToListen, startedGeneration == self.generation else { return }
            guard granted else {
                self.lastError = "没有麦克风权限。请在系统设置 → SkyPilot → 麦克风中允许。"
                AgentTrace.log("listener: microphone permission denied")
                self.wantsToListen = false
                self.startTask = nil
                return
            }
            do {
                try self.beginEngine()
                self.isListening = true
                self.lastError = nil
                self.startTask = nil
                AgentTrace.log("listener: microphone engine started")
                if let config = LLMSettings.shared.voiceConfig, config.realtimeURL != nil {
                    AgentTrace.log("listener: starting qwen realtime")
                    self.startRealtimeSession(config: config)
                } else {
                    AgentTrace.log("listener: using file transcription")
                }
            } catch {
                self.lastError = "持续监听启动失败：\(error.localizedDescription)"
                AgentTrace.log("listener: engine start failed: \(error.localizedDescription)")
                self.wantsToListen = false
                self.startTask = nil
                BackgroundAudioManager.shared.suspended = false
                self.teardownEngine(deactivate: true)
            }
        }
    }

    /// Stops the mic immediately, drops any queued utterance and releases the audio session back
    /// to the silent-audio keepalive manager.
    func stop() {
        AgentTrace.log("listener: stop (wasListening=\(isListening) chunks=\(audioChunks) maxLevel=\(audioMaxLevel))")
        wantsToListen = false
        generation += 1
        startTask?.cancel()
        startTask = nil
        uploadTask?.cancel()
        uploadTask = nil
        uploadToken = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        realtimeSession?.close()
        realtimeSession = nil
        resetSpeech()
        pendingWAV.removeAll()
        isTranscribing = false
        isListening = false
        lastHeard = nil
        partialTranscript = ""
        resetVAD()
        teardownEngine(deactivate: false)
        BackgroundAudioManager.shared.suspended = false
        if !BackgroundAudioManager.shared.isActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func beginEngine() throws {
        // The mic keeps us alive in the background; the silent player must let go of the session.
        BackgroundAudioManager.shared.suspended = true
        let session = AVAudioSession.sharedInstance()
        // Match the manual voice recorder's recording session shape (default processing + speaker
        // route). This is the configuration confirmed working for continuous listening on device;
        // BackgroundAudioManager is already suspended while the listener owns the session.
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
        try session.setActive(true)

        engine = AVAudioEngine()
        let input = engine.inputNode
        let inputFormat = input.inputFormat(forBus: 0)
        let route = session.currentRoute.inputs.map { "\($0.portType.rawValue):\($0.portName)" }.joined(separator: ",")
        AgentTrace.log("audio session ready: category=\(session.category.rawValue) mode=\(session.mode.rawValue) sampleRate=\(session.sampleRate) inputCh=\(session.inputNumberOfChannels) inputAvailable=\(session.isInputAvailable) route=\(route) nodeFormat=\(inputFormat.sampleRate)Hz/\(inputFormat.channelCount)ch/\(inputFormat.commonFormat.rawValue)/interleaved=\(inputFormat.isInterleaved)")
        try Self.installTap(on: input) { [weak self] chunk, level, start in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.process(chunk, level: level, start: start)
                }
            }
        }
        tapInstalled = true
        resetVAD()
        hotChunks = 0
        noiseFloor = 0.08
        audioChunks = 0
        audioMaxLevel = 0
        engine.prepare()
        try engine.start()
    }

    private func teardownEngine(deactivate: Bool) {
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        engine.stop()
        if deactivate {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    // MARK: - Voice activity detection

    private func resetVAD() {
        speechActive = false
        speechPCM = Data()
        preRoll = Data()
        speechDuration = 0
        silenceDuration = 0
        hotChunks = 0
    }

    private func process(_ chunk: Data, level: Float, start: TimeInterval) {
        guard isListening, wantsToListen, !chunk.isEmpty else { return }
        audioChunks += 1
        audioMaxLevel = max(audioMaxLevel, level)
        if audioChunks == 1 { AgentTrace.log("audio: first chunk level \(level)") }
        if audioChunks % 250 == 0 {
            AgentTrace.log("audio: chunks=\(audioChunks) maxLevel=\(audioMaxLevel) peakSample=\(chunk.count)")
        }
        if let realtimeSession {
            micOnset.observe(level: level, start: start, duration: Double(chunk.count) / 32000)
            realtimeSession.appendAudio(chunk)
            return
        }
        let threshold = max(0.24, min(0.50, noiseFloor + 0.16))
        let seconds = Double(chunk.count / 2) / sampleRate

        if !speechActive {
            preRoll.append(chunk)
            trimPreRoll()
            if level >= threshold {
                hotChunks += 1
                if hotChunks >= 2 {
                    speechActive = true
                    speechPCM = preRoll
                    speechDuration = Double(speechPCM.count / 2) / sampleRate
                    silenceDuration = 0
                    hotChunks = 0
                    preRoll.removeAll(keepingCapacity: true)
                }
            } else {
                hotChunks = 0
                noiseFloor = noiseFloor * 0.995 + level * 0.005
            }
        } else {
            speechPCM.append(chunk)
            speechDuration += seconds
            if level < threshold {
                silenceDuration += seconds
            } else {
                silenceDuration = 0
            }
            if speechDuration >= maxUtteranceSeconds
                || (silenceDuration >= endSilenceSeconds && speechDuration >= minSpeechSeconds) {
                finishUtterance()
            }
        }
    }

    private func trimPreRoll() {
        let maxBytes = Int(maxPreRollSeconds * sampleRate) * 2
        if preRoll.count > maxBytes {
            preRoll = preRoll.suffix(maxBytes)
        }
    }

    private func finishUtterance() {
        let pcm = speechPCM
        speechActive = false
        speechPCM = Data()
        preRoll.removeAll(keepingCapacity: true)
        speechDuration = 0
        silenceDuration = 0
        hotChunks = 0
        guard pcm.count > 3200 else { return } // ignore clicks / sub-0.1 s noises

        pendingWAV.append(VoiceRecorder.wav(pcm))
        drainUploadsIfNeeded()
    }

    // MARK: - Transcription queue

    // MARK: - Qwen-Audio-Realtime stream

    private func startRealtimeSession(config: VoiceConfig) {
        realtimeSession?.close()
        resetSpeech()
        let session = QwenRealtimeSession(config: config)
        let sessionGeneration = generation
        session.onReady = { [weak self] in
            guard let self, self.wantsToListen, self.generation == sessionGeneration else { return }
            self.lastError = nil
            AgentTrace.log("qwen: ready")
        }
        session.onSpeech = { [weak self, weak session] event in
            guard let self, self.wantsToListen, self.generation == sessionGeneration,
                  self.realtimeSession === session else { return }
            self.handleSpeech(event)
        }
        session.onError = { [weak self] message in
            guard let self, self.generation == sessionGeneration else { return }
            self.resetSpeech()
            self.lastError = "实时语音：\(message)"
            AgentTrace.log("qwen: error \(message)")
        }
        session.onDisconnect = { [weak self] message in
            guard let self, self.wantsToListen, self.generation == sessionGeneration else { return }
            self.resetSpeech()
            self.lastError = "实时语音断开：\(message)，正在重连…"
            AgentTrace.log("qwen: disconnect \(message)")
            self.scheduleRealtimeReconnect(generation: sessionGeneration)
        }
        realtimeSession = session
        session.connect()
    }

    private func handleSpeech(_ event: SpeechEvent) {
        let agent = PhoneAgent.shared
        switch event {
        case .final(_, let text) where !text.isEmpty:
            lastHeard = text
            lastError = nil
        case .failed(_, let message): lastError = "实时语音：\(message)"
        default: break
        }
        let onset: TimeInterval?
        if case .began = event { onset = micOnset.take(at: ProcessInfo.processInfo.systemUptime) }
        else { onset = nil }
        agent.receiveSpeech(event, localAudio: onset)
        partialTranscript = agent.speech.preview
        if !agent.speech.pending {
            speechWatchdog?.cancel()
            speechWatchdog = nil
        } else if speechWatchdog == nil {
            // Do not leave the task blocked if the server drops a final without closing the socket.
            speechWatchdog = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard let self, !Task.isCancelled else { return }
                    for id in agent.speech.expired(at: .now) {
                        self.handleSpeech(.failed(id, "转写超时，请重说"))
                    }
                }
            }
        }
    }

    func clearSpeechPreview() {
        speechWatchdog?.cancel()
        speechWatchdog = nil
        partialTranscript = ""
    }

    private func resetSpeech() {
        micOnset = VoiceOnset()
        clearSpeechPreview()
        PhoneAgent.shared.discardSpeech()
    }

    private func scheduleRealtimeReconnect(generation sessionGeneration: Int) {
        guard wantsToListen, generation == sessionGeneration, reconnectTask == nil else { return }
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled else { return }
            self.reconnectTask = nil
            guard self.wantsToListen, self.generation == sessionGeneration,
                  let config = LLMSettings.shared.voiceConfig, config.realtimeURL != nil else { return }
            self.startRealtimeSession(config: config)
        }
    }

    // MARK: - File transcription queue

    private func drainUploadsIfNeeded() {
        if let uploadTask, !uploadTask.isCancelled { return }
        guard !pendingWAV.isEmpty, let config = LLMSettings.shared.voiceConfig else { return }

        let token = UUID()
        uploadToken = token
        isTranscribing = true
        uploadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled, self.uploadToken == token, !self.pendingWAV.isEmpty {
                let wav = self.pendingWAV.removeFirst()
                do {
                    let text = try await VoiceRecorder.transcribe(wav: wav, config: config)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !Task.isCancelled, self.uploadToken == token else { return }
                    if !text.isEmpty {
                        self.lastHeard = text
                        self.lastError = nil
                        AgentTrace.log("file-transcribe: transcript received")
                        PhoneAgent.shared.receiveVoice(text)
                    }
                } catch {
                    guard !Task.isCancelled, self.uploadToken == token else { return }
                    self.lastError = "实时转写失败：\(error.localizedDescription)"
                    AgentTrace.log("file-transcribe: error \(error.localizedDescription)")
                }
            }
            guard self.uploadToken == token else { return }
            self.isTranscribing = false
            self.uploadTask = nil
            self.uploadToken = nil
            if !self.pendingWAV.isEmpty { self.drainUploadsIfNeeded() }
        }
    }

    // MARK: - Audio session interruptions

    @objc private func handleInterruption(_ notification: Notification) {
        guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        if type == .ended, wantsToListen, isListening {
            restartAfterInterruption()
        } else if type == .began {
            resetSpeech()
            lastError = "麦克风被系统占用（例如来电或其他录音），正在等待恢复…"
        }
    }

    @objc private func handleMediaServicesReset() {
        guard wantsToListen, isListening else { return }
        restartAfterInterruption()
    }

    private func restartAfterInterruption() {
        resetSpeech()
        let restartGeneration = generation
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, self.wantsToListen, restartGeneration == self.generation else { return }
            self.teardownEngine(deactivate: false)
            do {
                try self.beginEngine()
                self.isListening = true
                self.lastError = nil
            } catch {
                self.isListening = false
                self.lastError = "麦克风恢复失败：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - Audio tap

    nonisolated private static func installTap(
        on input: AVAudioInputNode,
        onChunk: @escaping @Sendable (Data, Float, TimeInterval) -> Void
    ) throws {
        let inputFormat = input.outputFormat(forBus: 0)
        guard let converter = AVAudioConverter(from: inputFormat, to: VoiceRecorder.format) else {
            throw NSError(domain: "voice", code: 0, userInfo: [NSLocalizedDescriptionKey: "No microphone input."])
        }
        var rawLogAt = Date.distantPast
        var rawMax: Float = 0
        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { buffer, _ in
            let start = ProcessInfo.processInfo.systemUptime - Double(buffer.frameLength) / inputFormat.sampleRate
            let target = VoiceRecorder.format
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate / inputFormat.sampleRate) + 1
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var fed = false
            converter.convert(to: out, error: nil) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return buffer
            }
            let samples = UnsafeBufferPointer(start: out.int16ChannelData![0], count: Int(out.frameLength))
            guard !samples.isEmpty else { return }
            let rms = sqrt(samples.reduce(0) { $0 + Float($1) * Float($1) } / Float(samples.count)) / Float(Int16.max)
            let level = max(0, min(1, (20 * log10(max(rms, 1e-6)) + 50) / 50))
            if AgentTrace.isEnabled {
                let frames = Int(buffer.frameLength)
                let channels = Int(buffer.format.channelCount)
                if let floats = buffer.floatChannelData?[0] {
                    let n = buffer.format.isInterleaved ? frames * channels : frames
                    var sum: Float = 0
                    for i in 0..<n { sum += floats[i] * floats[i] }
                    rawMax = max(rawMax, sqrt(sum / Float(max(n, 1))))
                } else if let ints = buffer.int16ChannelData?[0] {
                    let n = buffer.format.isInterleaved ? frames * channels : frames
                    var sum: Float = 0
                    for i in 0..<n { sum += Float(ints[i]) * Float(ints[i]) }
                    rawMax = max(rawMax, sqrt(sum / Float(max(n, 1))) / Float(Int16.max))
                }
                let now = Date()
                if now.timeIntervalSince(rawLogAt) > 2 {
                    rawLogAt = now
                    AgentTrace.log("audio tap raw: inFormat=\(inputFormat.sampleRate)Hz/\(channels)ch common=\(inputFormat.commonFormat.rawValue) interleaved=\(inputFormat.isInterleaved) frames=\(frames) rawMaxRMS=\(rawMax) convertedRMS=\(rms) convertedFrames=\(out.frameLength)")
                }
            }
            onChunk(Data(buffer: samples), level, start)
        }
    }
}
