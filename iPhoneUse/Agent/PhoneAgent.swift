//
//  PhoneAgent.swift
//  iPhoneUse
//
//  Prompt in, then an LLM drives this phone: CoreDevice screenshot -> chat
//  completion tool call -> CoreDevice tap/type/launch, until it calls `done`.
//

import ActivityKit
import AudioToolbox
import Foundation
import UIKit

private extension VoiceNavigation {
    var toolName: String {
        switch self {
        case .home: return "home"
        case .open: return "open_app"
        }
    }
}

private enum AgentDecisionRace {
    case decision(Decide.Decision)
    case failure(Error)
    case steered
    case cancelled
}

/// Holds the mutated chat history across the short-lived decision task so a steer can
/// cancel that task without corrupting the history the next attempt starts from.
private final class DecisionDraft: @unchecked Sendable {
    var messages: [[String: Any]]

    init(_ messages: [[String: Any]]) {
        self.messages = messages
    }
}

struct RunRecord: Codable, Identifiable {
    var id = UUID()
    var date: Date
    var prompt: String
    var model: String
    var outcome: String
    var log: String
    var entries: [ChatEntry]? // nil for runs recorded before the chat UI
}

/// One line of the chat: the user's prompt, the agent's words, or a step it took.
struct ChatEntry: Identifiable, Codable {
    enum Kind: String, Codable { case user, assistant, step }
    var id = UUID()
    let kind: Kind
    var text: String
    var thought: String? // a step's reasoning
    var shot: Bool? // a step's screenshot is at `shotURL`
    var touches: [CGPoint]? // where a tap / long press / swipe landed, as fractions of the screenshot

    static let shotsURL = URL.documentsDirectory.appending(path: "shots")
    var shotURL: URL { Self.shotsURL.appending(path: "\(id).jpg") }
}

@MainActor
final class PhoneAgent: ObservableObject {
    static let shared = PhoneAgent()

    @Published var log = ""
    @Published var entries: [ChatEntry] = []
    @Published var isRunning = false
    /// Set while the model waits on `ask_user_question`; the composer answers it.
    @Published private(set) var question: String?
    private var answerWaiter: CheckedContinuation<String, Never>?
    /// Mid-run instructions typed by the owner. The loop hands them to the model at its next step.
    /// The epoch lets the loop cancel a model request that is already in flight and restart it
    /// with the new instruction, without losing a steer that arrived just after a reply.
    private(set) var queuedSteers: [(text: String, epoch: Int)] = []
    private(set) var steerEpoch = 0 {
        didSet {
            decisionWake?.finish()
            transcriptWake?.finish()
        }
    }
    private var decisionWake: AsyncStream<Void>.Continuation?
    private var transcriptWake: AsyncStream<Void>.Continuation?
    private var warmInventory: Task<[String: String]?, Never>?
    private var inventoryExpiry = Date.distantPast
    @Published private(set) var voiceTiming: String?
    private var voiceClock: (id: String, onset: TimeInterval?, firstText: TimeInterval?)?
    private(set) var speech = SpeechBuffer()
    private var initialSpeech: (id: String, entry: UUID)?
    private var attemptedSpeech: String?
    private var openedForSpeech: String?
    @Published private(set) var history: [RunRecord] = []
    /// The run in progress, saved to history as it goes so a kill or reinstall mid-run keeps it.
    @Published private(set) var liveRun: RunRecord?
    /// 「待命」: stay on the home screen, listen for spoken commands, and run only when asked.
    @Published private(set) var isStandby = false
    @Published private(set) var isStandbyStarting = false
    @Published private(set) var standbyNotice: String?
    private var standbyStartTask: Task<Void, Never>?
    private var keepAliveHeld = false
    private var task: Task<Void, Never>?
    private var activity: Activity<AgentActivityAttributes>?
    private var activityState = AgentActivityAttributes.ContentState(step: 0, line: "Starting", running: true)

    private static let historyLimit = 50
    nonisolated private static let logURL = URL.documentsDirectory.appending(path: "agent.log")
    private static let historyURL = URL.documentsDirectory.appending(path: "history.json")

    private init() {
        history = (try? JSONDecoder().decode([RunRecord].self, from: Data(contentsOf: Self.historyURL))) ?? []
    }

    /// `continuing`: append to that earlier chat instead of starting one (a live voice call keeps
    /// all its tasks in one chat). The model still starts fresh each run.
    func run(prompt: String, continuing id: RunRecord.ID? = nil, speechID: String? = nil, voice: Bool = false) {
        guard !isRunning else { return }
        isRunning = true
        queuedSteers = []
        steerEpoch = 0
        KeyboardTray.clear()
        let settings = LLMSettings.shared
        if let id, var earlier = history.first(where: { $0.id == id }) {
            earlier.outcome = "running"
            log = earlier.log
            entries = earlier.entries ?? []
            liveRun = earlier
        } else {
            log = ""
            entries = []
            liveRun = RunRecord(date: .now, prompt: prompt, model: settings.model, outcome: "running", log: "", entries: [])
        }
        if let speechID {
            let entry = ChatEntry(kind: .user, text: prompt)
            initialSpeech = (speechID, entry.id)
            entries.append(entry)
        }
        saveLiveRun()
        startKeepAlive()
        startActivity(prompt: prompt)
        task = Task { [weak self] in
            guard let self else { return }
            let outcome: String
            if let problem = settings.problem {
                outcome = "error: \(problem)"
            } else {
                await Connection.shared.connect()
                if case .failed(let message) = Connection.shared.step {
                    outcome = "error: not connected: \(message)"
                } else if let config = settings.config {
                    DeviceSession.shared.startHeartbeat()
                    let voiceRun = isStandby && (voice || speechID != nil) && settings.earlyVoiceActions
                    outcome = await loop(prompt: speechID == nil ? prompt : nil, config: config, voice: voiceRun)
                    DeviceSession.shared.stopHeartbeat()
                } else {
                    outcome = "error: invalid settings"
                }
            }
            if let first = initialSpeech {
                liveRun?.prompt = "语音指令未完成"
                if let i = entries.firstIndex(where: { $0.id == first.entry }) { entries[i].text = "语音指令未完成" }
            }
            await say(outcome, as: .assistant, text: outcome.hasPrefix("done: ") ? String(outcome.dropFirst(6)) : outcome)
            saveLiveRun(outcome: outcome)
            liveRun = nil
            initialSpeech = nil
            voiceClock = nil
            attemptedSpeech = nil
            openedForSpeech = nil
            speech.discard()
            BackgroundVoiceListener.shared.clearSpeechPreview()
            queuedSteers = []
            // Pop on success, triple "nope" on failure; the user already knows when they hit Stop.
            if !Task.isCancelled { AudioServicesPlaySystemSound(outcome.hasPrefix("done: ") ? 1520 : 1521) }
            if !isStandby { stopKeepAlive() }
            isRunning = false
            endActivity()
        }
    }

    // MARK: - 待命

    /// 「待命」：先回到主屏幕，然后保持麦克风监听。空闲时不调用模型；一句话启动一项任务，
    /// 任务进行中再说的话沿用现有的实时 steer，说「结束本次任务」等则退出整个待命模式。
    func enterStandby() {
        AgentTrace.log("standby: 开启按钮被点")
        guard !isStandby, !isStandbyStarting else {
            AgentTrace.log("standby: ignored already standby/starting \(isStandby)/\(isStandbyStarting)")
            return
        }
        guard !isRunning else {
            standbyNotice = "当前还有任务在运行，先等它结束或停止它。"
            AgentTrace.log("standby: refused because isRunning")
            return
        }
        let settings = LLMSettings.shared
        if let problem = settings.problem {
            standbyNotice = "待命模式还缺少设置：\(problem)"
            AgentTrace.log("standby: refused missing model: \(problem)")
            return
        }
        guard settings.voiceConfig != nil else {
            standbyNotice = "待命模式需要语音转写，请先在 设置 → 语音输入 里配置服务商、API Key 和模型。"
            AgentTrace.log("standby: refused voiceConfig nil")
            return
        }
        guard settings.backgroundListeningEnabled else {
            standbyNotice = "请先在 设置 → 语音输入 里打开「持续语音监听」。"
            AgentTrace.log("standby: refused backgroundListening disabled")
            return
        }

        isStandby = true
        isStandbyStarting = true
        standbyNotice = nil
        startKeepAlive()
        AgentTrace.log("standby: entering (voice ok, bg listening on)")
        appLog.info("standby: entering")
        standbyStartTask = Task { [weak self] in
            guard let self else { return }
            await Connection.shared.connect()
            guard !Task.isCancelled else { return }
            if case .failed(let message) = Connection.shared.step {
                self.standbyNotice = "尚未连接设备：\(message)"
                AgentTrace.log("standby: connection failed: \(message)")
            } else {
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try DeviceSession.shared.agentHome()
                    }.value
                    guard !Task.isCancelled else { return }
                    self.prepareInventory()
                    AgentTrace.log("standby: home done; waiting for voice")
                } catch {
                    self.standbyNotice = "回到主屏幕失败：\(error.localizedDescription)"
                    AgentTrace.log("standby: home failed: \(error.localizedDescription)")
                }
            }
            guard !Task.isCancelled else { return }
            self.isStandbyStarting = false
            self.standbyStartTask = nil
        }
    }

    func leaveStandby() {
        guard isStandby || isStandbyStarting else { return }
        AgentTrace.log("standby: leave (wasRunning=\(isRunning))")
        isStandby = false
        isStandbyStarting = false
        standbyNotice = nil
        warmInventory?.cancel()
        warmInventory = nil
        voiceClock = nil
        standbyStartTask?.cancel()
        standbyStartTask = nil
        if isRunning { stop() }
        stopKeepAlive()
        appLog.info("standby: left")
    }

    /// Read once as standby becomes ready, in parallel with listening. Only the
    /// local display names and bundle IDs are cached, never a screen or audio.
    private func prepareInventory() {
        guard isStandby, inventoryExpiry <= Date() || warmInventory == nil else { return }
        inventoryExpiry = Date().addingTimeInterval(90)
        warmInventory = Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return nil }
            return try? DeviceSession.shared.getAllApps()
        }
    }

    private func standbyApps() async -> [String: String]? {
        guard isStandby else { return nil }
        prepareInventory()
        return await warmInventory?.value
    }

    private func recordFirstAction(started: TimeInterval) {
        // A final arriving during launch still belongs to this action. A new
        // utterance whose text arrived after dispatch must not inherit its time.
        guard let clock = voiceClock, let first = clock.firstText, first <= started else { return }
        let elapsed = Int((ProcessInfo.processInfo.systemUptime - first) * 1000)
        let recognition = clock.onset.map { "检测到说话至首段文字 \(Int((first - $0) * 1000)) ms · " } ?? ""
        let timing = recognition + "首段文字至首个操作返回 \(elapsed) ms"
        voiceTiming = timing
        voiceClock = nil
        AgentTrace.log("voice: \(timing)")
    }

    /// A speech start interrupts an old decision immediately, including while the
    /// recognizer has only tentative words. Appending more words must not starve a
    /// navigation request. A revision, another utterance or a final invalidates it.
    func receiveSpeech(_ event: SpeechEvent) {
        guard !isStandbyStarting, isRunning || isStandby else { return }
        let before = speech.draft
        let blocked = speech.blocking
        let ready = speech.accept(event, early: LLMSettings.shared.earlyVoiceActions && question == nil)
        let draft = speech.draft
        if before?.text != draft?.text { transcriptWake?.finish() }
        let now = ProcessInfo.processInfo.systemUptime
        if let draft, draft.id == event.id, before?.id != draft.id {
            if isStandby && !isRunning { prepareInventory() }
            let began: TimeInterval? = event == .began(event.id) ? now : nil
            voiceClock = (draft.id, began, nil)
        }
        if let draft, !draft.text.isEmpty, voiceClock?.id == draft.id, voiceClock?.firstText == nil {
            voiceClock?.firstText = now
        }
        let revised = before.map { draft?.text.hasPrefix($0.text) == false } ?? false
        let corrected = draft.map { VoiceNavigation.isCorrection($0.text) } == true
            && before.map { VoiceNavigation.isCorrection($0.text) } != true
        if blocked != speech.blocking || before?.id != draft?.id || revised || corrected {
            steerEpoch += 1
        }

        for item in ready {
            guard let text = item.final, !text.isEmpty else {
                if item.id == initialSpeech?.id || (item.early && !item.preview.isEmpty && isRunning) {
                    stop()
                    return
                }
                continue
            }
            if item.early, item.text.isEmpty, voiceClock?.firstText == nil {
                voiceClock = (item.id, voiceClock?.id == item.id ? voiceClock?.onset : nil, now)
            }
            if isStandby && isStandbyExitCommand(text) {
                leaveStandby()
                return
            }
            let command = text.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation }
            if ["停", "停下", "停止", "停一下", "暂停", "取消", "算了", "别动", "不要了", "stop", "cancel"].contains(command) {
                if isRunning { stop() }
                return
            }
            if let first = initialSpeech, first.id == item.id {
                // Replace the one transient row. No ASR hypotheses enter model history.
                initialSpeech = nil
                liveRun?.prompt = text
                if let i = entries.firstIndex(where: { $0.id == first.entry }) { entries[i].text = text }
                log += "task: \(text)\n"
                saveLiveRun()
                updateActivity(line: text, step: nil)
            } else {
                receiveVoice(text)
            }
        }

        if let draft, isStandby, !isRunning, VoiceNavigation.canStart(draft.text),
           !isStandbyExitCommand(draft.text) {
            run(prompt: "正在听…", speechID: draft.id)
        }
    }

    /// Loss of the audio source is never an implicit confirmation or a partial submit.
    func discardSpeech() {
        guard speech.pending else { return }
        let shouldStop = initialSpeech != nil || (speech.blocking && !speech.preview.isEmpty)
        speech.discard()
        steerEpoch += 1
        if isRunning && shouldStop { stop() }
    }

    /// Entry point for final voice transcripts. While an ordinary task is running
    /// this is the old steer path. In standby, idle speech starts a task; speech during a task
    /// still steers it. An explicit "结束本次任务" exits the whole mode instead.
    func receiveVoice(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        AgentTrace.log("voice: receive (\(trimmed.prefix(120))) standby=\(isStandby) starting=\(isStandbyStarting) running=\(isRunning)")
        guard isStandby else {
            if isRunning { steer(trimmed) }
            return
        }
        guard !isStandbyStarting else { return }
        if isStandbyExitCommand(trimmed) {
            leaveStandby()
            return
        }
        if isRunning {
            steer(trimmed)
        } else {
            AgentTrace.log("voice: starting task")
            run(prompt: trimmed, voice: true)
        }
    }

    private func isStandbyExitCommand(_ text: String) -> Bool {
        let compact = text.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation }
        let strong: [String] = [
            "结束本次任务", "结束这个任务", "结束这次任务", "结束当前任务",
            "结束本轮任务", "结束这轮任务", "结束待命", "结束待命模式",
            "退出待命", "停止待命", "待命结束", "取消待命", "关闭待命",
            "停止监听", "退出监听", "关闭监听", "结束监听",
            "endthistask", "endthetask", "stopstandby", "exitstandby",
            "stoplistening", "endlistening",
        ]
        if strong.contains(where: { compact.contains($0) }) { return true }
        if compact == "结束" || compact == "结束吧" || compact == "结束了" { return true }
        if compact.contains("结束") && (compact.contains("任务") || compact.contains("待命") || compact.contains("监听")) {
            return true
        }
        if (compact.contains("退出") || compact.contains("停止") || compact.contains("关闭")) && compact.contains("待命") {
            return true
        }
        return false
    }

    func stop() {
        speech.discard()
        BackgroundVoiceListener.shared.clearSpeechPreview()
        task?.cancel()
        queuedSteers = []
        answer("")
    }

    /// Adds an instruction while the agent is working. If the model asked the owner a question,
    /// the same text is treated as the answer instead.
    func steer(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isRunning, !trimmed.isEmpty else { return }
        if question != nil {
            answer(trimmed)
            return
        }
        steerEpoch += 1
        queuedSteers.append((trimmed, steerEpoch))
        let entry = ChatEntry(kind: .user, text: trimmed)
        entries.append(entry)
        let time = Date().formatted(date: .omitted, time: .standard)
        log += "\(time) owner steer: \(trimmed)\n"
        saveLiveRun()
        updateActivity(line: "补充指令：\(trimmed.prefix(48))", step: nil)
    }

    /// Drops only the steers that were included in the completed model request. A newer steer
    /// (with a later epoch) stays queued for the next observation.
    private func consumeSteers(through epoch: Int) {
        queuedSteers.removeAll { $0.epoch <= epoch }
    }

    func answer(_ text: String) {
        question = nil
        answerWaiter?.resume(returning: text)
        answerWaiter = nil
    }

    private func waitForAnswer(_ text: String, epoch: Int? = nil) async -> String {
        if let epoch, epoch != steerEpoch || speech.blocking { return "" }
        return await withCheckedContinuation { waiter in
            if Task.isCancelled { return waiter.resume(returning: "") }
            question = text
            answerWaiter = waiter
        }
    }

    func deleteRun(_ id: UUID) {
        guard id != liveRun?.id else { return }
        removeShots(history.filter { $0.id == id })
        history.removeAll { $0.id == id }
        try? JSONEncoder().encode(history).write(to: Self.historyURL, options: .atomic)
    }

    func clearHistory() {
        removeShots(history)
        history = []
        try? FileManager.default.removeItem(at: Self.historyURL)
    }

    private func saveLiveRun(outcome: String? = nil) {
        guard var run = liveRun else { return }
        if let outcome { run.outcome = outcome }
        run.log = log
        run.entries = entries
        liveRun = run
        if let i = history.firstIndex(where: { $0.id == run.id }) {
            history[i] = run
        } else {
            history.insert(run, at: 0)
            removeShots(Array(history.dropFirst(Self.historyLimit)))
            history = Array(history.prefix(Self.historyLimit))
        }
        try? JSONEncoder().encode(history).write(to: Self.historyURL, options: .atomic)
    }

    private func removeShots(_ runs: [RunRecord]) {
        for entry in runs.flatMap({ $0.entries ?? [] }) where entry.shot == true {
            try? FileManager.default.removeItem(at: entry.shotURL)
        }
    }

    // Silent audio / low-accuracy location keep us alive while other apps are in front.
    private func startKeepAlive() {
        guard !keepAliveHeld else { return }
        keepAliveHeld = true
        BackgroundAudioManager.shared.requestStart()
        BackgroundLocationManager.shared.requestStart()
        BackgroundVoiceListener.shared.start()
    }

    private func stopKeepAlive() {
        guard keepAliveHeld else { return }
        keepAliveHeld = false
        BackgroundAudioManager.shared.requestStop()
        BackgroundLocationManager.shared.requestStop()
        BackgroundVoiceListener.shared.stop()
    }

    // Lock Screen / Dynamic Island mirror of the log. At most one: any leftover
    // activity (from a crash or an earlier run) is ended before a new one starts.
    private func startActivity(prompt: String) {
        for old in Activity<AgentActivityAttributes>.activities {
            Task { await old.end(nil, dismissalPolicy: .immediate) }
        }
        activityState = .init(step: 0, line: "Starting", running: true)
        do {
            activity = try Activity.request(
                attributes: AgentActivityAttributes(prompt: prompt, startedAt: .now),
                content: ActivityContent(state: activityState, staleDate: nil)
            )
        } catch {
            appLog.error("Live Activity failed to start: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func updateActivity(line: String, step: Int?) {
        guard let activity else { return }
        activityState.line = line
        if let step { activityState.step = step }
        let content = ActivityContent(state: activityState, staleDate: nil)
        Task { await activity.update(content) }
    }

    private func endActivity() {
        guard let activity else { return }
        activityState.running = false
        let content = ActivityContent(state: activityState, staleDate: nil)
        self.activity = nil
        Task { await activity.end(content, dismissalPolicy: .immediate) }
    }

    /// Test hook, no LLM: "open com.apple.Preferences; wait 2; tap 0.26 0.2; shot a".
    /// Coordinates are 0...1; shots land in Documents.
    func runScript(_ script: String) {
        isRunning = true
        startKeepAlive()
        task = Task.detached { [weak self] in
            await Connection.shared.connect()
            let device = DeviceSession.shared
            for line in script.split(separator: ";").map({ $0.split(separator: " ").map(String.init) }) where !line.isEmpty {
                let n = line.dropFirst().compactMap { Double($0) }.map { CGFloat($0) }
                let t0 = Date()
                do {
                    switch line[0] {
                    case "open": try device.agentLaunch(bundleID: line[1])
                    case "tap": try device.agentTouch(from: CGPoint(x: n[0], y: n[1]), to: CGPoint(x: n[0], y: n[1]))
                    case "swipe": try device.agentTouch(from: CGPoint(x: n[0], y: n[1]), to: CGPoint(x: n[2], y: n[3]))
                    case "press": try device.agentTouch(from: CGPoint(x: n[0], y: n[1]), to: CGPoint(x: n[0], y: n[1]), holdMs: 800)
                    case "type": try device.agentType(line.dropFirst().joined(separator: " "))
                    case "paste":
                        let text = line.dropFirst().joined(separator: " ")
                        await MainActor.run { UIPasteboard.general.string = text }
                        try device.agentPaste()
                    case "home": try device.agentHome()
                    case "wait": try? await Task.sleep(for: .seconds(n[0]))
                    case "orientation":
                        let orientation = try device.agentDisplayOrientation()
                        await self?.say("display orientation: \(orientation)")
                    case "shot":
                        let image = try device.agentScreenshot()
                        try image.write(to: URL.documentsDirectory.appending(path: "\(line[1]).\(image.first == 0xFF ? "jpg" : "png")"))
                    case "live": try LiveScreen.shared.start(device)
                    case "unlive": await self?.say(LiveScreen.shared.stop())
                    default: break
                    }
                    await self?.say(String(format: "ok: %@ (%.0f ms)", line.joined(separator: " "), Date().timeIntervalSince(t0) * 1000))
                } catch {
                    await self?.say("failed: \(line.joined(separator: " ")): \(error.localizedDescription)")
                }
            }
            await self?.say("script done")
            await self?.finishScript()
        }
    }

    #if DEBUG
    /// `-demoChat YES`: a scripted preview run with bundled screenshots and a question, so the
    /// complete Codex-style layout can be checked in the Simulator (no device, no LLM).
    func runDemo() {
        guard !isRunning else { return }
        isRunning = true
        queuedSteers = []
        steerEpoch = 0
        let demoPrompt = "打开设置，查看关于本机信息"
        entries = []
        liveRun = RunRecord(date: .now, prompt: demoPrompt, model: "预览示例", outcome: "running", log: "", entries: [])
        saveLiveRun()
        task = Task { [weak self] in
            guard let self else { return }
            await self.say("task: \(demoPrompt)", as: .user, text: demoPrompt)
            await self.runDemoSteps()
        }
    }

    private func runDemoSteps() async {
        let steps: [(call: String, thought: String, touch: CGPoint?)] = [
            ("open_app name=设置", "先打开「设置」App。", nil),
            ("tap x=174 y=342", "点进「通用」，设备信息都在里面。", CGPoint(x: 0.31, y: 0.33)),
            ("tap x=166 y=369", "再打开「关于本机」，就能看到型号和系统版本。", CGPoint(x: 0.30, y: 0.38)),
        ]
        for (i, step) in steps.enumerated() {
            try? await Task.sleep(for: .seconds(1.25))
            if Task.isCancelled { break }
            await say(step.0, step: i + 1, text: "\(i + 1). \(step.0)", thought: step.1,
                      image: Self.demoShot(i), touches: step.touch.map { [$0] })
            if i == 1 {
                let question = "已经进入「通用」。要继续打开「关于本机」吗？"
                await say("question", as: .assistant, text: question)
                if UserDefaults.standard.bool(forKey: "demoAutoAnswer") {
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(1))
                        self?.answer("继续")
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                }
                let answer = await waitForAnswer(question)
                if Task.isCancelled || answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { break }
                await say("answer", as: .user, text: answer)
            }
        }
        let summary = "已打开「关于本机」：iPhone 17 Pro，系统版本 iOS 26.5。"
        if Task.isCancelled {
            saveLiveRun(outcome: "stopped")
        } else {
            await say("done", as: .assistant, text: summary)
            saveLiveRun(outcome: "done: \(summary)")
        }
        liveRun = nil
        isRunning = false
        queuedSteers = []
    }

    private static func demoShot(_ i: Int) -> Data? {
        if let url = Bundle.main.url(forResource: "demo-step-\(i + 1)", withExtension: "jpg"),
           let data = try? Data(contentsOf: url) {
            return data
        }
        let size = CGSize(width: 450, height: 975)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor(hue: CGFloat(i) * 0.13, saturation: 0.35, brightness: 0.9, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            ("\(i + 1)" as NSString).draw(at: CGPoint(x: 160, y: 380), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 160)])
        }.jpegData(compressionQuality: 0.7)
    }
    #endif

    private func finishScript() {
        stopKeepAlive()
        isRunning = false
    }

    /// Appends to the chat (as `text`, defaulting to `line`), the log and the Live Activity.
    /// A step can carry its reasoning and its screenshot (JPEG), shown together in the carousel.
    nonisolated private func say(_ line: String, step: Int? = nil, as kind: ChatEntry.Kind = .step, text: String? = nil,
                                 thought: String? = nil, image: Data? = nil, touches: [CGPoint]? = nil) async {
        let time = Date().formatted(date: .omitted, time: .standard)
        let stamped = (thought.map { "\(time) · \($0)\n" } ?? "") + "\(time) \(line)\n"
        var entry = ChatEntry(kind: kind, text: text ?? line, thought: thought)
        entry.touches = touches
        if let image {
            try? FileManager.default.createDirectory(at: ChatEntry.shotsURL, withIntermediateDirectories: true)
            entry.shot = (try? image.write(to: entry.shotURL)) != nil
        }
        await MainActor.run { [entry] in
            self.log += stamped
            self.entries.append(entry)
            self.updateActivity(line: line, step: step)
            self.saveLiveRun()
        }
        if let handle = try? FileHandle(forWritingTo: Self.logURL) {
            handle.seekToEndOfFile()
            handle.write(Data(stamped.utf8))
            try? handle.close()
        } else {
            try? Data(stamped.utf8).write(to: Self.logURL)
        }
    }

    /// Returns the outcome line for the history.
    nonisolated private func loop(prompt: String?, config: LLMConfig, voice: Bool) async -> String {
        let device = DeviceSession.shared
        if let prompt { await say("task: \(prompt)", as: .user, text: prompt) }

        let apps: [String: String]
        do {
            if let cached = await standbyApps(), !cached.isEmpty {
                apps = cached
            } else {
                apps = try device.getAllApps()
            }
        } catch {
            return "error: no tunnel: \(error.localizedDescription)"
        }
        var messages: [[String: Any]] = []
        var navigation: VoiceNavigation?
        var pendingFrame: (tool: String, time: Date)?
        var triedFinalNavigation = false
        var streamRequested = false
        defer { if streamRequested { LiveScreen.shared.stop() } }

        var step = 0
        while step < config.maxSteps {
            if Task.isCancelled { return "stopped" }
            if Spend.exceeded { return "error: \(Spend.reachedMessage)" }
            let spentBefore = Decide.spent
            defer { Spend.add(Decide.spent - spentBefore) }

            // Navigation and normal decisions share this one serial device/model loop.
            // Never run a regular tool against an unfinished instruction.
            let turn = await MainActor.run {
                (notes: self.queuedSteers.map(\.text), epoch: self.steerEpoch,
                 task: prompt ?? self.liveRun?.prompt ?? "", blocked: self.speech.blocking,
                 draft: self.speech.draft, early: LLMSettings.shared.earlyVoiceActions)
            }
            if turn.blocked {
                if let item = turn.draft, turn.early,
                   let result = await navigateWhileListening(item, epoch: turn.epoch, device: device,
                                                             apps: apps, config: config, streamRequested: &streamRequested) {
                    navigation = result.action
                    pendingFrame = (result.action.toolName, result.time)
                }
                // For a compound request, overlap first-frame setup with the
                // rest of the sentence. Pure app switches need no screen at all.
                if !streamRequested, let item = turn.draft, let navigation,
                   !navigation.completesCommand(item.text, apps: apps),
                   !VoiceNavigation.isCorrection(item.text), await steerEpoch == turn.epoch {
                    await startScreenIfNeeded(device, requested: &streamRequested)
                }
                // Wake on a changed stable transcript, a final/failed event, or cancellation.
                await waitForTranscript(epoch: turn.epoch, text: turn.draft?.text)
                continue
            }

            // A short command can be finalized before any usable delta or while
            // the app inventory is loading. It should still take the local path.
            if voice, step == 0, turn.notes.isEmpty, !triedFinalNavigation {
                triedFinalNavigation = true
                if navigation == nil, let action = VoiceNavigation.direct(turn.task, apps: apps),
                   await steerEpoch == turn.epoch, !Task.isCancelled,
                   let time = await dispatchNavigation(action, device: device, partial: false, epoch: turn.epoch) {
                    navigation = action
                    pendingFrame = (action.toolName, time)
                }
                if let navigation, navigation.completesCommand(turn.task, apps: apps),
                   await steerEpoch == turn.epoch, !Task.isCancelled {
                    return "done: 已执行\(navigation.label)指令。"
                }
            }
            guard !Task.isCancelled, await steerEpoch == turn.epoch else { continue }
            await startScreenIfNeeded(device, requested: &streamRequested)
            if let pendingFrame {
                await waitForFreshFrame(tool: pendingFrame.tool, after: pendingFrame.time, epoch: turn.epoch)
            }
            guard !Task.isCancelled, await steerEpoch == turn.epoch else { continue }
            let t0 = Date()
            let raw: Data
            do {
                raw = try await Self.captureScreenshot(device, after: pendingFrame?.time)
            } catch {
                return "error: screenshot failed: \(error.localizedDescription)"
            }
            let tShot = Date().timeIntervalSince(t0)
            guard !Task.isCancelled, await steerEpoch == turn.epoch else { continue }
            pendingFrame = nil
            if messages.isEmpty { messages = Decide.firstMessages(task: turn.task, config: config) }
            var draft = messages
            if let navigation {
                draft.append(["role": "user", "content":
                    "Device status: \(navigation.label) already executed while listening. Do not repeat it. Follow the final instruction and verify the current screen."])
            }
            let outcome = await decideWhileListening(
                task: turn.task, messages: &draft, screenshot: raw, step: step + 1,
                config: config, ownerNotes: turn.notes, epoch: turn.epoch
            )
            if Task.isCancelled { return "stopped" }
            guard await steerEpoch == turn.epoch else { continue }
            let decision: Decide.Decision
            switch outcome {
            case .decision(let result): decision = result
            case .steered: continue
            case .cancelled: return "stopped"
            case .failure(let error): return "error: LLM: \(error.localizedDescription)"
            }
            let (reply, image, timing) = (decision.reply, decision.image, decision.timing)

            guard let call = (reply["tool_calls"] as? [[String: Any]])?.first,
                  let function = call["function"] as? [String: Any],
                  let name = function["name"] as? String,
                  let callID = call["id"] as? String else {
                step += 1
                await say("model replied without an action: \(reply["content"] as? String ?? "")")
                messages.append(["role": "user", "content": "Call exactly one tool."])
                continue
            }
            let args = (function["arguments"] as? String)
                .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
            let thought = (reply["content"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let keys = ["tap": ["x", "y"], "long_press": ["x", "y"], "swipe": ["x1", "y1", "x2", "y2"]][name] ?? []
            let touches = stride(from: 0, to: keys.count, by: 2).map {
                CGPoint(x: Self.num(args[keys[$0]]) / image.size.width, y: Self.num(args[keys[$0 + 1]]) / image.size.height)
            }
            // Check and consume atomically at dispatch, not when the network wins
            // the race. In particular, no screenshot write or chat update before a tap.
            guard await acceptDecision(epoch: turn.epoch), !Task.isCancelled else { continue }
            messages = draft
            step += 1
            let duplicate = navigation?.matches(name, args: args) == true
            if name != "wait" && !duplicate { navigation = nil }
            var result = "ok"
            if duplicate {
                result = "Already performed during speech. Verify the current screen and continue."
            } else if name == "wait" {
                let seconds = max(1.0, min(5.0, Double(Self.num(args["seconds"]))))
                await settle(milliseconds: Int(seconds * 1000), epoch: turn.epoch)
            } else if name != "done" && name != "ask_user_question" {
                do {
                    let started = ProcessInfo.processInfo.systemUptime
                    try await Self.perform(name, args, imageSize: image.size, apps: apps, device: device)
                    if name != "type" { pendingFrame = (name, Date()) }
                    await recordFirstAction(started: started)
                } catch {
                    result = "error: \(error.localizedDescription)"
                }
            }
            if Task.isCancelled { return "stopped" }
            let actionLabel = duplicate ? "已执行，跳过" : name
            await say(String(format: "%d %@ %@  (shot %.1fs, %@)", step, actionLabel, Self.compact(args), tShot, timing), step: step,
                      text: "\(step). \(actionLabel) \(Self.compact(args))", thought: thought, image: image.data,
                      touches: touches.isEmpty ? nil : touches)

            if Task.isCancelled { return "stopped" }
            if name == "done" || name == "ask_user_question" {
                let status = await MainActor.run { (epoch: self.steerEpoch, standby: self.isStandby) }
                guard !Task.isCancelled, status.epoch == turn.epoch else {
                    messages.append(["role": "tool", "tool_call_id": callID, "content": "Interrupted by the owner. Re-evaluate."])
                    step -= 1
                    continue
                }
                if name == "ask_user_question" || !status.standby {
                    try? device.agentLaunch(bundleID: Bundle.main.bundleIdentifier ?? "")
                }
            }
            if name == "done" {
                // Models sometimes put the answer in their message and leave the summary empty.
                let summary = (args["summary"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? thought ?? ""
                return "done: \(summary)"
            }
            if name == "ask_user_question" {
                let question = args["question"] as? String ?? ""
                await say("question: \(question)", step: step, as: .assistant, text: question)
                let answer = await waitForAnswer(question, epoch: turn.epoch)
                if Task.isCancelled { return "stopped" }
                if answer.isEmpty {
                    messages.append(["role": "tool", "tool_call_id": callID, "content": "Question interrupted. No confirmation was given."])
                    step -= 1
                    continue
                }
                await say("answer: \(answer)", as: .user, text: answer)
                messages.append(["role": "tool", "tool_call_id": callID, "content": "The user answered: \(answer)"])
                continue
            }
            if result.hasPrefix("error:") { await say(result) }
            messages.append(["role": "tool", "tool_call_id": callID, "content": result])
            // Keyboard staging is local and may not repaint until the next poll.
            if name == "type" { await settle(milliseconds: 150, epoch: turn.epoch) }
        }
        return "gave up after \(config.maxSteps) steps"
    }

    nonisolated private func startScreenIfNeeded(_ device: DeviceSession, requested: inout Bool) async {
        guard !requested, !Task.isCancelled else { return }
        requested = true
        do {
            try LiveScreen.shared.start(device)
        } catch {
            await say("no live screen, using screenshots: \(error.localizedDescription)")
        }
    }

    /// Wait for a post-action frame and a short quiet interval, bounded for
    /// continuously animated screens. Never reuse the pre-action JPEG on timeout.
    nonisolated private func waitForFreshFrame(tool: String, after time: Date, epoch: Int) async {
        let opening = tool == "open_app" || tool == "home"
        let minimum: TimeInterval = opening ? 0.28 : (tool == "swipe" ? 0.20 : 0.12)
        let limit: TimeInterval = opening ? 1.05 : 0.66
        var previous: (date: Date, pixels: [UInt8])?
        while !Task.isCancelled, await steerEpoch == epoch {
            let elapsed = Date().timeIntervalSince(time)
            if elapsed >= limit || elapsed < 0 { break }
            if elapsed >= minimum, let sample = LiveScreen.shared.sample(after: time) {
                // A static app may emit only one frame after the touch.
                if Date().timeIntervalSince(sample.date) >= 0.14 { break }
                if let old = previous {
                    if sample.date.timeIntervalSince(old.date) >= 0.075 {
                        let changed = zip(old.pixels, sample.pixels).filter { abs(Int($0) - Int($1)) > 12 }.count
                        if changed <= 3 { break }
                        previous = sample
                    }
                } else {
                    previous = sample
                }
            } else if elapsed > minimum + 0.18, previous == nil {
                break // stream unavailable, use a fresh CoreDevice screenshot
            }
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    private func settle(milliseconds: Int, epoch: Int) async {
        for _ in 0..<(milliseconds / 50) {
            guard !Task.isCancelled, epoch == steerEpoch else { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func acceptDecision(epoch: Int) -> Bool {
        guard !Task.isCancelled, !speech.blocking, steerEpoch == epoch else { return false }
        consumeSteers(through: epoch)
        return true
    }

    /// The guards and waiter installation happen on the same actor as the
    /// callbacks. This also catches events that arrived during device I/O.
    private func waitForTranscript(epoch: Int, text: String?) async {
        guard !Task.isCancelled, epoch == steerEpoch, speech.blocking, speech.draft?.text == text else { return }
        let (stream, signal) = AsyncStream<Void>.makeStream()
        transcriptWake = signal
        defer { transcriptWake = nil }
        for await _ in stream {}
    }

    private func waitForSteer(epoch: Int) async -> AgentDecisionRace {
        guard epoch == steerEpoch else { return .steered }
        let (stream, signal) = AsyncStream<Void>.makeStream()
        decisionWake = signal
        defer { decisionWake = nil }
        for await _ in stream {}
        return Task.isCancelled ? .cancelled : .steered
    }

    /// At most one speculative model request and one launch per utterance.
    nonisolated private func navigateWhileListening(
        _ item: SpeechBuffer.Item, epoch: Int, device: DeviceSession, apps: [String: String],
        config: LLMConfig, streamRequested: inout Bool
    ) async -> (action: VoiceNavigation, time: Date)? {
        guard !Task.isCancelled, VoiceNavigation.canStart(item.text),
              await openedForSpeech != item.id else { return nil }

        let action: VoiceNavigation
        if let direct = VoiceNavigation.direct(item.text, apps: apps) {
            guard await speech.draft?.text == item.text else { return nil }
            action = direct
        } else {
            guard VoiceNavigation.mentionsApp(item.text, apps: apps),
                  await reserveSuggestion(item.id, epoch: epoch) else { return nil }
            await startScreenIfNeeded(device, requested: &streamRequested)
            guard !Task.isCancelled, await steerEpoch == epoch,
                  let raw = try? await Self.captureScreenshot(device),
                  !Task.isCancelled, await steerEpoch == epoch else { return nil }
            let instruction = """
            The owner is still speaking. Only open an app explicitly requested by name in this
            unfinished instruction. Copy its exact spoken name. If it is ambiguous, negated,
            hypothetical, just mentioned, or the app is already open, call wait. Never infer
            missing details. No other action is authorized. Unfinished instruction: \(item.text)
            """
            // Throwaway draft: never replay a partial command or its tool call in the final turn.
            var draft = Decide.firstMessages(task: instruction, config: config)
            let result = await decideWhileListening(
                task: instruction, messages: &draft, screenshot: raw, step: 1,
                config: config, ownerNotes: [], epoch: epoch, navigationOnly: true
            )
            guard case .decision(let decision) = result, let current = await speech.draft,
                  current.id == item.id,
                  let suggestion = VoiceNavigation.suggested(decision.reply, text: item.text, apps: apps),
                  VoiceNavigation.suggested(decision.reply, text: current.text, apps: apps) == suggestion
            else { return nil }
            action = suggestion
        }

        guard await reserveNavigation(item, epoch: epoch),
              let time = await dispatchNavigation(action, device: device, partial: true, epoch: epoch) else { return nil }
        return (action, time)
    }

    nonisolated private func dispatchNavigation(
        _ action: VoiceNavigation, device: DeviceSession, partial: Bool, epoch: Int
    ) async -> Date? {
        guard !Task.isCancelled, await steerEpoch == epoch else { return nil }
        do {
            let started = ProcessInfo.processInfo.systemUptime
            switch action {
            case .home: try device.agentHome()
            case .open(let bundle, _): try device.agentLaunch(bundleID: bundle)
            }
            let time = Date()
            await recordFirstAction(started: started)
            await say((partial ? "边说边做 · " : "语音 · ") + action.label)
            return time
        } catch {
            AgentTrace.log("voice: local navigation failed, falling back to full decision")
            return nil
        }
    }

    private func reserveSuggestion(_ id: String, epoch: Int) -> Bool {
        guard steerEpoch == epoch, speech.draft?.id == id, attemptedSpeech != id else { return false }
        attemptedSpeech = id
        return true
    }

    private func reserveNavigation(_ item: SpeechBuffer.Item, epoch: Int) -> Bool {
        guard steerEpoch == epoch, !Task.isCancelled, LLMSettings.shared.earlyVoiceActions,
              question == nil, let current = speech.draft, current.id == item.id,
              current.text.hasPrefix(item.text), !VoiceNavigation.isCorrection(current.text),
              openedForSpeech != item.id else { return false }
        openedForSpeech = item.id
        return true
    }

    /// Runs one model decision while watching the owner's steer counter. If a steer arrives
    /// first, the request is cancelled, its draft history is dropped, and the loop retries
    /// immediately against the latest live-screen frame.
    nonisolated private func decideWhileListening(
        task: String, messages: inout [[String: Any]], screenshot: Data, step: Int,
        config: LLMConfig, ownerNotes: [String], epoch: Int, navigationOnly: Bool = false
    ) async -> AgentDecisionRace {
        let draft = DecisionDraft(messages)
        let work = Task { () -> AgentDecisionRace in
            do {
                let decision = try await Decide.next(
                    task: task, messages: &draft.messages, screenshot: screenshot,
                    step: step, config: config, ownerNotes: ownerNotes, navigationOnly: navigationOnly
                )
                return .decision(decision)
            } catch {
                return .failure(error)
            }
        }

        let first: AgentDecisionRace = await withTaskGroup(of: AgentDecisionRace.self) { group in
            group.addTask { await work.value }
            group.addTask { await self.waitForSteer(epoch: epoch) }
            let first = await group.next() ?? .cancelled
            work.cancel()
            group.cancelAll()
            return first
        }

        work.cancel()
        _ = await work.value
        if case .decision = first { messages = draft.messages }
        return first
    }

    /// Captures the current screen, retrying a broken CoreDevice connection once or twice.
    /// A stale LiveScreen frame is only a fallback for that step: if the web socket/stream has
    /// stalled, stop it and start it again so subsequent steps get live frames instead of
    /// poisoning the tunnel with repeated display-screenshot requests.
    nonisolated private static func captureScreenshot(_ device: DeviceSession, after: Date? = nil) async throws -> Data {
        var lastError: Error?
        for attempt in 0..<3 {
            let wasStale = LiveScreen.shared.hasStaleFrame(maxAge: 3.0)
            do {
                let data = try device.agentScreenshot(after: after)
                if wasStale {
                    LiveScreen.shared.stop()
                    do { try LiveScreen.shared.start(device) } catch {
                        appLog.error("LiveScreen restart failed: \(error.localizedDescription, privacy: .public)")
                    }
                }
                return data
            } catch {
                lastError = error
                if attempt == 2 { break }
                appLog.error("Screenshot failed (attempt \(attempt + 1)); reconnecting: \(error.localizedDescription, privacy: .public)")
                LiveScreen.shared.stop()
                do {
                    try await Task.detached(priority: .userInitiated) { try DeviceSession.shared.startTunnel() }.value
                } catch {
                    await Connection.shared.connect(force: true)
                }
                do { try LiveScreen.shared.start(device) } catch {
                    appLog.error("LiveScreen restart failed after reconnect: \(error.localizedDescription, privacy: .public)")
                }
                try? await Task.sleep(for: .milliseconds(800))
            }
        }
        throw lastError ?? NSError(domain: "agent", code: 1, userInfo: [NSLocalizedDescriptionKey: "screenshot failed"])
    }

    nonisolated private static func perform(_ name: String, _ args: [String: Any], imageSize: CGSize, apps: [String: String],
                                             device: DeviceSession) async throws {
        func point(_ x: String, _ y: String) -> CGPoint {
            CGPoint(x: num(args[x]) / imageSize.width, y: num(args[y]) / imageSize.height)
        }
        try Task.checkCancellation()
        switch name {
        case "tap":
            let p = point("x", "y")
            try device.agentTouch(from: p, to: p)
        case "long_press":
            let p = point("x", "y")
            try device.agentTouch(from: p, to: p, holdMs: 800)
        case "swipe":
            try device.agentTouch(from: point("x1", "y1"), to: point("x2", "y2"))
        case "type":
            let text = args["text"] as? String ?? ""
            if !KeyboardTray.stage(text) {
                if KeyboardTray.containerURL == nil {
                    // No App Group entitlement in this signing (common for ad-hoc iPad installs).
                    // Put the text in a private pasteboard representation; the keyboard shows a
                    // "剪贴板备用模式" state and reads it only when the owner taps 插入文字.
                    await MainActor.run { KeyboardTray.stageOnPasteboard(text) }
                } else {
                    throw NSError(domain: "agent", code: 4, userInfo: [
                        NSLocalizedDescriptionKey: "SkyPilot 键盘的共享区写入失败。请先安装并启用 SkyPilot 键盘（允许完全访问），也可以改用 paste。",
                    ])
                }
            }
        case "paste":
            let text = args["text"] as? String ?? ""
            await MainActor.run { UIPasteboard.general.string = text }
            try Task.checkCancellation()
            try device.agentPaste()
        case "home":
            try device.agentHome()
        case "open_app":
            let appName = args["name"] as? String ?? args["bundle_id"] as? String ?? ""
            guard let bundleID = Decide.appBundleID(appName, in: apps) else {
                let similar = Decide.similarApps(appName, in: apps)
                throw NSError(domain: "agent", code: 3, userInfo: [NSLocalizedDescriptionKey: "No app named \"\(appName)\""
                    + (similar.isEmpty ? "." : ". Similar: " + similar.joined(separator: ", "))])
            }
            try device.agentLaunch(bundleID: bundleID)
        default:
            throw NSError(domain: "agent", code: 1, userInfo: [NSLocalizedDescriptionKey: "unknown tool \(name)"])
        }
        // ponytail: 1519 is the undocumented "peek" tap; UIFeedbackGenerator is silent while
        // another app is in front, which is where the agent acts.
        AudioServicesPlaySystemSound(1519)
    }

    nonisolated private static func num(_ value: Any?) -> CGFloat {
        if let n = value as? NSNumber { return CGFloat(n.doubleValue) }
        if let s = value as? String, let d = Double(s) { return CGFloat(d) }
        return 0
    }

    nonisolated private static func compact(_ args: [String: Any]) -> String {
        args.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
    }
}
