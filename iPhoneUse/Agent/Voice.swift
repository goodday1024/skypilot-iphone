//
//  Voice.swift
//  iPhoneUse
//
//  Manual voice drafts: stream to Qwen as we record, or upload a WAV at the end.
//

import AVFoundation

@MainActor
final class LevelMeter: ObservableObject {
    /// Recent input levels, 0...1, newest last.
    @Published var levels: [Float] = []
}

@MainActor
final class VoiceRecorder: ObservableObject {
    static let shared = VoiceRecorder()

    enum State { case idle, recording, transcribing }
    @Published private(set) var state = State.idle
    /// Input levels live apart from `state` so only the waveform redraws on each audio chunk.
    let meter = LevelMeter()
    @Published private(set) var error: String?

    static let levelCount = 60
    nonisolated static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!

    private var engine = AVAudioEngine()
    private var pcm = Data()
    private var manualSession: QwenRealtimeSession?

    private init() {}

    func start() async {
        guard state == .idle else { return }
        error = nil
        guard await AVAudioApplication.requestRecordPermission() else {
            error = "Allow microphone access in Settings to use voice."
            return
        }
        guard state == .idle, !Task.isCancelled else { return }
        let config = LLMSettings.shared.voiceConfig
        if let config, config.realtimeURL == nil {
            let endpoint = config.endpoint
            var warmUp = URLRequest(url: endpoint)
            warmUp.httpMethod = "HEAD"
            URLSession.shared.dataTask(with: warmUp).resume()
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, options: .defaultToSpeaker)
            try session.setActive(true)
            engine = AVAudioEngine()
            pcm = Data()
            meter.levels = []
            try Self.installTap(on: engine.inputNode) { [weak self] chunk, level in
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.state == .recording else { return }
                        self.pcm.append(chunk)
                        self.manualSession?.streamRecording(self.pcm)
                        self.meter.levels = (self.meter.levels + [level]).suffix(Self.levelCount)
                    }
                }
            }
            try engine.start()
            if let config, config.realtimeURL != nil {
                let socket = QwenRealtimeSession(config: config, turnMode: .pushToTalk)
                manualSession = socket
                socket.onError = { [weak socket] _ in socket?.close() }
                socket.connect()
            }
            state = .recording
        } catch {
            self.error = error.localizedDescription
            stopEngine()
        }
    }

    /// Stops recording and returns the transcript, or nil on failure (see `error`).
    func finish() async -> String? {
        guard state == .recording else { return nil }
        stopEngine()
        state = .transcribing
        defer {
            manualSession?.close()
            manualSession = nil
            pcm = Data()
            state = .idle
        }
        let settings = LLMSettings.shared
        guard let config = settings.voiceConfig else {
            error = "请先在设置 → 语音输入中配置转写服务商、API Key 和模型。"
            return nil
        }
        if let manualSession, !manualSession.matches(config) {
            error = "录音时转写配置已更改，请重新录制。"
            return nil
        }
        do {
            let text: String
            if config.realtimeURL != nil {
                // A disconnected socket has not committed anything yet. On a fresh
                // socket the stream offset starts at zero, so no audio is lost.
                if manualSession?.closed == true { manualSession = nil }
                let socket = manualSession ?? QwenRealtimeSession(config: config, turnMode: .pushToTalk)
                manualSession = socket
                text = try await socket.transcribeOnce(pcm: pcm)
            } else {
                text = try await Self.transcribe(wav: Self.wav(pcm), config: config)
            }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            self.error = "转写失败：\(error.localizedDescription)"
            return nil
        }
    }

    private func stopEngine() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Runs on the audio thread, so it must not inherit the main actor.
    nonisolated private static func installTap(on input: AVAudioInputNode,
                                               onChunk: @escaping @Sendable (Data, Float) -> Void) throws {
        let inputFormat = input.outputFormat(forBus: 0)
        guard let converter = AVAudioConverter(from: inputFormat, to: format) else {
            throw NSError(domain: "voice", code: 0, userInfo: [NSLocalizedDescriptionKey: "No microphone input."])
        }
        // The first callback runs on the audio thread; this local state is only touched there.
        var rawLogAt = Date.distantPast
        var rawMax: Float = 0
        input.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { buffer, _ in
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / inputFormat.sampleRate) + 1
            guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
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
            let level = max(0, min(1, (20 * log10(max(rms, 1e-6)) + 50) / 50)) // -50...0 dB
            if AgentTrace.isEnabled {
                // Diagnostic: prove whether the microphone or the converter produced the silence.
                let frames = Int(buffer.frameLength)
                let channels = Int(buffer.format.channelCount)
                var rawSum: Float = 0
                if let floats = buffer.floatChannelData?[0] {
                    let n = buffer.format.isInterleaved ? frames * channels : frames
                    for i in 0..<n { rawSum += floats[i] * floats[i] }
                    rawMax = max(rawMax, sqrt(rawSum / Float(max(n, 1))))
                } else if let ints = buffer.int16ChannelData?[0] {
                    let n = buffer.format.isInterleaved ? frames * channels : frames
                    for i in 0..<n { rawSum += Float(ints[i]) * Float(ints[i]) }
                    rawMax = max(rawMax, sqrt(rawSum / Float(max(n, 1))) / Float(Int16.max))
                }
                let now = Date()
                if now.timeIntervalSince(rawLogAt) > 2 {
                    rawLogAt = now
                    AgentTrace.log("audio tap raw: inFormat=\(inputFormat.sampleRate)Hz/\(channels)ch common=\(inputFormat.commonFormat.rawValue) interleaved=\(inputFormat.isInterleaved) frames=\(frames) rawMaxRMS=\(rawMax) convertedRMS=\(rms) convertedFrames=\(out.frameLength)")
                }
            }
            onChunk(Data(buffer: samples), level)
        }
    }

    nonisolated static func wav(_ pcm: Data) -> Data {
        func le<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        let rate = UInt32(format.sampleRate)
        var data = Data("RIFF".utf8) + le(UInt32(36 + pcm.count)) + Data("WAVEfmt ".utf8)
        data += le(UInt32(16)) + le(UInt16(1)) + le(UInt16(1)) + le(rate) + le(rate * 2) + le(UInt16(2)) + le(UInt16(16))
        return data + Data("data".utf8) + le(UInt32(pcm.count)) + pcm
    }

    nonisolated static func transcribe(wav: Data, config: VoiceConfig) async throws -> String {
        var request = URLRequest(url: config.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        if !config.apiKey.isEmpty {
            request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        }
        if config.usesOpenRouterFormat {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            var body: [String: Any] = [
                "model": config.model,
                "input_audio": ["data": wav.base64EncodedString(), "format": "wav"],
            ]
            if !config.language.isEmpty { body["language"] = config.language }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        } else {
            // Standard OpenAI-compatible /audio/transcriptions: multipart/form-data with a WAV file.
            let boundary = "SkyPilot-\(UUID().uuidString)"
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            request.httpBody = multipartAudioBody(wav: wav, boundary: boundary, config: config)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let text = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["text"] as? String else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw NSError(domain: "voice", code: (response as? HTTPURLResponse)?.statusCode ?? 0,
                          userInfo: [NSLocalizedDescriptionKey: String(body.prefix(400))])
        }
        return text
    }

    nonisolated private static func multipartAudioBody(wav: Data, boundary: String, config: VoiceConfig) -> Data {
        var body = Data()
        func append(_ string: String) { body.append(Data(string.utf8)) }
        func field(_ name: String, _ value: String) {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            append(value)
            append("\r\n")
        }
        field("model", config.model)
        if !config.language.isEmpty { field("language", config.language) }
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"file\"; filename=\"skydive-audio.wav\"\r\n")
        append("Content-Type: audio/wav\r\n\r\n")
        body.append(wav)
        append("\r\n--\(boundary)--\r\n")
        return body
    }
}
