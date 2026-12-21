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
    let text: String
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
    private(set) var steerEpoch = 0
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
    func run(prompt: String, continuing id: RunRecord.ID? = nil) {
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
                    outcome = await loop(prompt: prompt, config: config) // nonisolated: runs off the main actor
                    DeviceSession.shared.stopHeartbeat()
                } else {
                    outcome = "error: invalid settings"
                }
            }
            await say(outcome, as: .assistant, text: outcome.hasPrefix("done: ") ? String(outcome.dropFirst(6)) : outcome)
            saveLiveRun(outcome: outcome)
            liveRun = nil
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
        standbyStartTask?.cancel()
        standbyStartTask = nil
        if isRunning { stop() }
        stopKeepAlive()
        appLog.info("standby: left")
    }

    /// Entry point for `BackgroundVoiceListener` transcripts. While an ordinary task is running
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
            run(prompt: trimmed)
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

    private func waitForAnswer(_ text: String) async -> String {
        await withCheckedContinuation { waiter in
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
    nonisolated private func loop(prompt: String, config: LLMConfig) async -> String {
        let device = DeviceSession.shared
        await say("task: \(prompt)", as: .user, text: prompt)

        let apps: [String: String]
        do {
            apps = try device.getAllApps()
        } catch {
            return "error: no tunnel: \(error.localizedDescription)"
        }
        var messages = Decide.firstMessages(task: prompt, config: config)
        do {
            try LiveScreen.shared.start(device)
        } catch {
            await say("no live screen, using screenshots: \(error.localizedDescription)")
        }
        defer { LiveScreen.shared.stop() }

        for step in 1...config.maxSteps {
            if Task.isCancelled { return "stopped" }
            if Spend.exceeded { return "error: \(Spend.reachedMessage)" }
            let spentBefore = Decide.spent
            defer { Spend.add(Decide.spent - spentBefore) }

            // Steers matter immediately: do not wait for an in-flight model request to finish.
            // Each attempt reads the newest frame from LiveScreen and races the request against
            // the owner's steer counter. A winning steer discards the draft and tries again with
            // the new instruction and a fresh screenshot.
            var decision: Decide.Decision?
            var tShot = 0.0
            while decision == nil {
                if Task.isCancelled { return "stopped" }
                let t0 = Date()
                let raw: Data
                do {
                    raw = try await Self.captureScreenshot(device)
                } catch {
                    return "error: screenshot failed: \(error.localizedDescription)"
                }
                tShot = Date().timeIntervalSince(t0)

                let turn = await MainActor.run { [weak self] in
                    guard let self else { return (notes: [String](), epoch: 0) }
                    return (self.queuedSteers.map(\.text), self.steerEpoch)
                }
                let outcome = await decideWhileListening(
                    task: prompt, messages: &messages, screenshot: raw, step: step,
                    config: config, ownerNotes: turn.notes, epoch: turn.epoch
                )
                switch outcome {
                case .decision(let result):
                    decision = result
                    await MainActor.run { [weak self] in self?.consumeSteers(through: turn.epoch) }
                case .steered:
                    await say("收到新要求，正在用最新画面重新判断。")
                case .cancelled:
                    return "stopped"
                case .failure(let error):
                    if Task.isCancelled { return "stopped" }
                    return "error: LLM: \(error.localizedDescription)"
                }
            }
            guard let decision else { return "stopped" }
            let (reply, image, timing) = (decision.reply, decision.image, decision.timing)

            guard let call = (reply["tool_calls"] as? [[String: Any]])?.first,
                  let function = call["function"] as? [String: Any],
                  let name = function["name"] as? String,
                  let callID = call["id"] as? String else {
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
            await say(String(format: "%d %@ %@  (shot %.1fs, %@)", step, name, Self.compact(args), tShot, timing), step: step,
                      text: "\(step). \(name) \(Self.compact(args))", thought: thought, image: image.data,
                      touches: touches.isEmpty ? nil : touches)

            if name == "done" {
                let inStandby = await MainActor.run { [weak self] in self?.isStandby ?? false }
                if !inStandby { try? device.agentLaunch(bundleID: Bundle.main.bundleIdentifier ?? "") }
                // Models sometimes put the answer in their message and leave the summary empty.
                let summary = (args["summary"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? thought ?? ""
                return "done: \(summary)"
            }
            if name == "ask_user_question" {
                let question = args["question"] as? String ?? ""
                try? device.agentLaunch(bundleID: Bundle.main.bundleIdentifier ?? "")
                await say("question: \(question)", step: step, as: .assistant, text: question)
                let answer = await waitForAnswer(question)
                if Task.isCancelled { return "stopped" }
                await say("answer: \(answer)", as: .user, text: answer)
                messages.append(["role": "tool", "tool_call_id": callID, "content": "The user answered: \(answer)"])
                continue
            }
            let result: String
            do {
                try await Self.perform(name, args, imageSize: image.size, apps: apps, device: device)
                result = "ok"
            } catch {
                result = "error: \(error.localizedDescription)"
                await say(result)
            }
            messages.append(["role": "tool", "tool_call_id": callID, "content": result])
            let settleMs = name == "open_app" ? 2000 : (name == "wait" ? 150 : 1000)
            try? await Task.sleep(for: .milliseconds(settleMs))
        }
        return "gave up after \(config.maxSteps) steps"
    }

    /// Runs one model decision while watching the owner's steer counter. If a steer arrives
    /// first, the request is cancelled, its draft history is dropped, and the loop retries
    /// immediately against the latest live-screen frame.
    nonisolated private func decideWhileListening(
        task: String, messages: inout [[String: Any]], screenshot: Data, step: Int,
        config: LLMConfig, ownerNotes: [String], epoch: Int
    ) async -> AgentDecisionRace {
        let draft = DecisionDraft(messages)
        let work = Task { () -> AgentDecisionRace in
            do {
                let decision = try await Decide.next(
                    task: task, messages: &draft.messages, screenshot: screenshot,
                    step: step, config: config, ownerNotes: ownerNotes
                )
                return .decision(decision)
            } catch {
                return .failure(error)
            }
        }

        let first: AgentDecisionRace = await withTaskGroup(of: AgentDecisionRace.self) { group in
            group.addTask { await work.value }
            group.addTask { [weak self] in
                while !Task.isCancelled {
                    if Task.isCancelled { return .cancelled }
                    let current = await MainActor.run { [weak self] in self?.steerEpoch ?? epoch }
                    if Task.isCancelled { return .cancelled }
                    if current != epoch { return .steered }
                    try? await Task.sleep(for: .milliseconds(120))
                }
                return .cancelled
            }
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
    nonisolated private static func captureScreenshot(_ device: DeviceSession) async throws -> Data {
        var lastError: Error?
        for attempt in 0..<3 {
            let wasStale = LiveScreen.shared.hasStaleFrame(maxAge: 3.0)
            do {
                let data = try device.agentScreenshot()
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
        switch name {
        case "tap":
            let p = point("x", "y")
            try device.agentTouch(from: p, to: p)
        case "long_press":
            let p = point("x", "y")
            try device.agentTouch(from: p, to: p, holdMs: 800)
        case "swipe":
            try device.agentTouch(from: point("x1", "y1"), to: point("x2", "y2"))
        case "wait":
            let seconds = max(1.0, min(5.0, Double(num(args["seconds"]))))
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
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
