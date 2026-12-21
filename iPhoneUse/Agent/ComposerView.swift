import SwiftUI

/// The Codex-style input card shared by the home screen and a running task.
/// Typing sends a new task from home, a steer while a task is running, or an answer to the
/// model's question. When the draft is empty and a run is active, the same button stops it.
struct SDComposer: View {
    @Binding var text: String
    let placeholder: String
    var voiceEnabled: Bool = true
    var autoFocus: Bool = false
    var showsStopWhenEmpty: Bool = false
    var onSubmit: (String) -> Void
    var onStop: (() -> Void)? = nil

    @ObservedObject private var voice = VoiceRecorder.shared
    @ObservedObject private var listener = BackgroundVoiceListener.shared
    @ObservedObject private var agent = PhoneAgent.shared
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let error = voice.error, voice.state == .idle {
                Text(error)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.sdRed)
                    .lineLimit(2)
                    .padding(.horizontal, 15)
                    .padding(.top, 11)
            }

            Group {
                if voice.state == .idle {
                    TextField(placeholder, text: $text, axis: .vertical)
                        .font(.system(size: 15.5))
                        .foregroundStyle(Color.sdText)
                        .tint(Color.sdAccent)
                        .lineLimit(1...5)
                        .focused($focused)
                        .padding(.horizontal, 15)
                        .padding(.top, voice.error == nil ? 14 : 8)
                } else {
                    HStack(spacing: 9) {
                        SDWaveform(meter: voice.meter, transcribing: voice.state == .transcribing)
                        Text(voice.state == .recording ? "正在听…" : "正在转写…")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.sdSecondary)
                            .fixedSize()
                    }
                    .padding(.horizontal, 15)
                    .padding(.top, voice.error == nil ? 13 : 8)
                    .frame(height: 42)
                }
            }

            HStack(spacing: 8) {
                if listener.isListening {
                    Image(systemName: "waveform.badge.mic")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.sdAccent)
                        .frame(width: 32, height: 32)
                        .background(Color.sdSurface, in: Circle())
                        .accessibilityHidden(true)
                    Text(listenerLine)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(listener.lastError == nil ? Color.sdAccent : Color.sdRed)
                        .lineLimit(1)
                        .accessibilityLabel(listenerLine)
                } else {
                    Button(action: toggleVoice) {
                        Image(systemName: voice.state == .recording ? "stop.fill" : "mic.fill")
                            .font(.system(size: voice.state == .recording ? 11 : 14, weight: .semibold))
                            .foregroundStyle(voice.state == .recording ? Color.sdRed : (voiceEnabled ? Color.sdSecondary : Color.sdTertiary))
                            .frame(width: 32, height: 32)
                            .background(Color.sdSurface, in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!voiceEnabled || voice.state == .transcribing)
                    .opacity(voiceEnabled ? 1 : 0.45)
                    .accessibilityLabel(voice.state == .recording ? "停止录音" : "语音输入")

                    if voice.state == .idle {
                        Text(voiceEnabled ? "" : "在设置中配置语音")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color.sdTertiary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 0)

                trailingButton
            }
            .padding(.horizontal, 9)
            .padding(.top, 6)
            .padding(.bottom, 8)
        }
        .background(Color.sdCard, in: RoundedRectangle(cornerRadius: 23, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 23, style: .continuous)
                .stroke(Color.sdBorder, lineWidth: 0.9)
        }
        .shadow(color: Color.sdShadow, radius: 18, x: 0, y: 7)
        .onAppear {
            if autoFocus { focusSoon() }
        }
        .onChange(of: autoFocus) { _, wantsFocus in
            if wantsFocus { focusSoon() }
        }
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var listenerLine: String {
        if !listener.partialTranscript.isEmpty { return "正在听：\(listener.partialTranscript)" }
        if listener.isTranscribing { return "正在转写刚说的话…" }
        if let error = listener.lastError { return error }
        if agent.isStandby { return "待命中 · 直接说要做什么" }
        return "实时监听中 · 直接说新要求"
    }

    private var canSend: Bool {
        !trimmed.isEmpty && voice.state != .transcribing && voice.state != .recording
    }

    @ViewBuilder
    private var trailingButton: some View {
        if showsStopWhenEmpty, trimmed.isEmpty, voice.state == .idle, let onStop {
            Button(action: onStop) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(Color.sdBackground)
                    .frame(width: 34, height: 34)
                    .background(Color.sdText, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("停止任务")
        } else {
            Button(action: submit) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(canSend ? Color.sdBackground : Color.sdTertiary)
                    .frame(width: 34, height: 34)
                    .background(canSend ? Color.sdText : Color.sdSurfaceStrong, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel("发送")
        }
    }

    private func submit() {
        guard canSend else { return }
        let value = trimmed
        focused = false
        onSubmit(value)
    }

    private func toggleVoice() {
        guard voiceEnabled, voice.state != .transcribing else { return }
        if voice.state == .recording {
            Task { @MainActor in
                guard let result = await voice.finish(), !result.isEmpty else { return }
                text = text.isEmpty ? result : text + " " + result
                try? await Task.sleep(for: .milliseconds(90))
                focused = true
            }
        } else {
            focused = false
            Task { await voice.start() }
        }
    }

    private func focusSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
            focused = true
        }
    }
}

/// Input level bars, newest on the right. The row width is fixed so typing never shifts the card.
struct SDWaveform: View {
    @ObservedObject var meter: LevelMeter
    let transcribing: Bool

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .overlay(alignment: .trailing) {
                let emptyCount = max(0, 24 - meter.levels.count)
                let row = Array(repeating: Float(0), count: emptyCount) + meter.levels.suffix(24)
                HStack(spacing: 2) {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, level in
                        Capsule()
                            .frame(width: 2.5, height: 3 + CGFloat(level) * 23)
                    }
                }
                .foregroundStyle(transcribing ? Color.sdTertiary : Color.sdAccent)
            }
            .clipped()
            .overlay {
                if transcribing {
                    ProgressView().controlSize(.small)
                }
            }
            .animation(.linear(duration: 0.08), value: meter.levels)
    }
}
