import SwiftUI
import UIKit

struct LiveViewerRequest: Identifiable {
    let id: UUID // the run ID
}

struct ShotViewerRequest: Identifiable {
    let id: UUID // the ChatEntry ID
    let runID: UUID
}

/// The task page: Codex-style header, the latest real screenshot, the reasoning/action timeline
/// and a composer that can stop, answer, or steer the model while it is working.
struct TaskThreadView: View {
    @ObservedObject var agent: PhoneAgent
    @ObservedObject var llm: LLMSettings
    let runID: UUID
    let width: CGFloat
    let onBack: () -> Void
    let onNewTask: () -> Void
    let onRetry: (String) -> Void

    @State private var prompt = ""
    @State private var liveViewer: LiveViewerRequest?
    @State private var shotRequest: ShotViewerRequest?
    @State private var showDeleteConfirmation = false

    private var record: RunRecord? { agent.history.first(where: { $0.id == runID }) }
    private var isLive: Bool { agent.isRunning && agent.liveRun?.id == runID }
    private var isRunning: Bool { isLive }

    private var promptText: String {
        if isLive, let live = agent.liveRun { return live.prompt }
        return record?.prompt ?? ""
    }

    private var entries: [ChatEntry] {
        sdEntries(for: runID, agent: agent)
    }

    /// The first user entry echoes the initial prompt, which the page shows in its own bubble.
    private var visibleEntries: [ChatEntry] {
        var list = entries
        if let echo = list.firstIndex(where: { $0.kind == .user && $0.text == promptText }) {
            list.remove(at: echo)
        }
        return list
    }

    private var shots: [ChatEntry] { entries.filter { $0.shot == true } }
    private var latestShot: ChatEntry? { shots.last }
    private var stepCount: Int { entries.filter { $0.kind == .step }.count }

    private var finishKind: FinishKind? {
        guard !isRunning, let record else { return nil }
        if record.isSuccessful { return .success }
        if record.wasStopped { return .stopped }
        if record.isErrored { return .failure }
        return nil
    }

    private var finishText: String {
        guard let record else { return "" }
        if record.isSuccessful {
            let s = record.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            return s.isEmpty ? "任务已完成。" : s
        }
        if record.wasStopped { return "已停止，没有继续执行。" }
        if record.isErrored { return record.summary }
        return record.summary
    }

    private var finalEntryID: UUID? {
        guard !isRunning else { return nil }
        return visibleEntries.last(where: { $0.kind == .assistant })?.id
    }

    private struct RowItem: Identifiable {
        let entry: ChatEntry
        let stepNumber: Int?
        let isFinal: Bool
        var id: UUID { entry.id }
    }

    private var rows: [RowItem] {
        var n = 0
        return visibleEntries.map { entry in
            var step: Int?
            if entry.kind == .step {
                n += 1
                step = n
            }
            return RowItem(entry: entry, stepNumber: step, isFinal: entry.id == finalEntryID)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let record {
                content(record)
            } else {
                missingRecord
            }
        }
        .background(Color.sdBackground.ignoresSafeArea())
        .confirmationDialog("删除这个任务？", isPresented: $showDeleteConfirmation, titleVisibility: .visible) {
            Button("删除任务", role: .destructive) {
                agent.deleteRun(runID)
                onBack()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("操作记录和截图会一并删除，无法恢复。")
        }
        .fullScreenCover(item: $liveViewer) { request in
            LiveScreenViewer(agent: agent, runID: request.id)
        }
        .sheet(item: $shotRequest) { request in
            ShotPager(shots: shotsForRun(request.runID), initial: request.id)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            SDCircleButton(symbol: "chevron.left", label: "返回") { onBack() }
            Spacer(minLength: 2)
            VStack(spacing: 3) {
                Text(sdTaskTitle(promptText, limit: 22))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.sdText)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    if isRunning {
                        Circle().fill(Color.sdAccent).frame(width: 5, height: 5)
                    } else {
                        Circle().fill(headerTint).frame(width: 5, height: 5)
                    }
                    Text(headerSubtitle)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.sdSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 2)
            Menu {
                Button {
                    onRetry(promptText)
                } label: {
                    Label("再运行一次", systemImage: "arrow.clockwise")
                }
                .disabled(isRunning)

                Button {
                    UIPasteboard.general.string = promptText
                } label: {
                    Label("复制任务文本", systemImage: "doc.on.doc")
                }

                Divider()

                Button(role: .destructive) {
                    showDeleteConfirmation = true
                } label: {
                    Label("删除任务", systemImage: "trash")
                }
                .disabled(isRunning)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(Color.sdText)
                    .frame(width: 38, height: 38)
                    .background(Color.sdSurface, in: Circle())
                    .overlay(Circle().stroke(Color.sdHairline, lineWidth: 0.8))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("任务选项")
        }
        .padding(.horizontal, 16)
        .frame(height: 54)
    }

    private var headerSubtitle: String {
        if isRunning {
            return agent.isStandby ? "待命中 · 正在操作 · \(stepCount) 步" : "正在操作 · \(stepCount) 步"
        }
        if let record {
            switch finishKind {
            case .success: return "已完成 · \(stepCount) 步"
            case .stopped: return "已停止"
            case .failure: return "未完成"
            case .none: return record.stateLabel
            }
        }
        return ""
    }

    private var headerTint: Color {
        switch finishKind {
        case .success: return .sdGreen
        case .failure: return .sdOrange
        case .stopped: return .sdTertiary
        case .none: return .sdSecondary
        }
    }

    private func content(_ record: RunRecord) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 13) {
                    Color.clear.frame(height: 0).id("thread-top")
                    PromptBubble(text: promptText)
                        .padding(.top, 4)

                    LiveStage(
                        entries: entries,
                        isRunning: isRunning,
                        finishKind: finishKind,
                        containerWidth: width - 32,
                        onExpand: { liveViewer = LiveViewerRequest(id: runID) }
                    )

                    ForEach(rows) { item in
                        ThreadEntryRow(
                            entry: item.entry,
                            stepNumber: item.stepNumber,
                            isFinal: item.isFinal,
                            finishKind: finishKind,
                            finalText: finishText,
                            onTapShot: { entry in
                                shotRequest = ShotViewerRequest(id: entry.id, runID: runID)
                            }
                        )
                    }

                    if isRunning {
                        ThinkingRow()
                            .padding(.top, 2)
                    }

                    Color.clear.frame(height: 1).id("thread-bottom")
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomBar(record)
            }
            .onAppear {
                DispatchQueue.main.async {
                    proxy.scrollTo("thread-top", anchor: .top)
                }
            }
        }
    }

    @ViewBuilder
    private func bottomBar(_ record: RunRecord) -> some View {
        VStack(spacing: 8) {
            if isRunning, agent.isStandby {
                HStack(spacing: 6) {
                    Image(systemName: "waveform.badge.mic")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text("待命模式 · 这条结束后继续等待")
                        .font(.system(size: 11.5, weight: .medium))
                    Spacer(minLength: 4)
                    Button("结束待命") { agent.leaveStandby() }
                        .font(.system(size: 11.5, weight: .semibold))
                        .buttonStyle(.plain)
                }
                .foregroundStyle(Color.sdSecondary)
                .padding(.horizontal, 4)
            }
            if isRunning {
                if let question = agent.question {
                    QuestionCard(question: question) { agent.stop() }
                }
                SDComposer(
                    text: $prompt,
                    placeholder: agent.question == nil ? "随时补充要求，SkyPilot 会立刻调整…" : "回答 SkyPilot 的问题…",
                    voiceEnabled: llm.voiceAvailable,
                    autoFocus: agent.question != nil,
                    showsStopWhenEmpty: agent.question == nil,
                    onSubmit: { value in
                        if agent.question != nil { agent.answer(value) } else { agent.steer(value) }
                        prompt = ""
                    },
                    onStop: { agent.stop() }
                )
            } else {
                EndActions(
                    finishKind: finishKind ?? .stopped,
                    onNewTask: onNewTask,
                    onRetry: { onRetry(promptText) }
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(Color.sdBackground.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.sdBorder.opacity(0.55))
                .frame(height: 0.6)
        }
    }

    private var missingRecord: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "questionmark.folder")
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(Color.sdTertiary)
            Text("这个任务已经不在了")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.sdText)
            Text("它可能已被删除。返回首页，开始一个新任务吧。")
                .font(.system(size: 13))
                .foregroundStyle(Color.sdSecondary)
                .multilineTextAlignment(.center)
            Button("返回首页", action: onBack)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.sdBackground)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(Color.sdText, in: Capsule())
            Spacer()
        }
        .padding(24)
    }

}

enum FinishKind {
    case success, stopped, failure

    var title: String {
        switch self {
        case .success: return "任务完成"
        case .stopped: return "任务已停止"
        case .failure: return "任务未完成"
        }
    }

    var symbol: String {
        switch self {
        case .success: return "checkmark"
        case .stopped: return "stop.fill"
        case .failure: return "exclamationmark"
        }
    }

    var tint: Color {
        switch self {
        case .success: return .sdGreen
        case .stopped: return .sdTertiary
        case .failure: return .sdOrange
        }
    }
}

// MARK: - Run lookups

@MainActor
func sdEntries(for id: UUID, agent: PhoneAgent) -> [ChatEntry] {
    if agent.isRunning, agent.liveRun?.id == id { return agent.entries }
    return agent.history.first(where: { $0.id == id })?.entries ?? []
}

@MainActor
func shotsForRun(_ id: UUID) -> [ChatEntry] {
    sdEntries(for: id, agent: .shared).filter { $0.shot == true }
}

// MARK: - Prompt and timeline cells

private struct PromptBubble: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 15.5, weight: .regular))
            .foregroundStyle(Color.sdText)
            .multilineTextAlignment(.leading)
            .textSelection(.enabled)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color.sdBubble, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .frame(maxWidth: 316, alignment: .trailing)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

private struct ThreadEntryRow: View {
    let entry: ChatEntry
    let stepNumber: Int?
    let isFinal: Bool
    let finishKind: FinishKind?
    let finalText: String
    let onTapShot: (ChatEntry) -> Void

    var body: some View {
        if isFinal, let finishKind {
            FinishCard(kind: finishKind, text: finalText)
        } else {
            switch entry.kind {
            case .user:
                SteerBubble(text: entry.text)
            case .assistant:
                AssistantBlock(text: entry.text)
            case .step:
                StepRow(entry: entry, number: stepNumber ?? 0, onTapShot: onTapShot)
            }
        }
    }
}

private struct SteerBubble: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 15))
            .foregroundStyle(Color.sdText)
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
            .background(Color.sdBubble, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .frame(maxWidth: 300, alignment: .trailing)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .textSelection(.enabled)
    }
}

private struct AssistantBlock: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            SkydiveMark(size: 22)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 15))
                .foregroundStyle(Color.sdText)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }
}

struct FinishCard: View {
    let kind: FinishKind
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            ZStack {
                Circle().fill(kind.tint.opacity(0.14)).frame(width: 30, height: 30)
                Image(systemName: kind.symbol)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(kind.tint)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(kind.title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(Color.sdText)
                Text(text)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.sdText.opacity(0.84))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.sdCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.sdBorder, lineWidth: 0.9)
        }
    }
}

private struct StepRow: View {
    let entry: ChatEntry
    let number: Int
    let onTapShot: (ChatEntry) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            ZStack {
                Circle().fill(Color.sdSurface).frame(width: 26, height: 26)
                Text("\(number)")
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.sdSecondary)
            }
            .padding(.top, 1)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Image(systemName: meta.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.sdSecondary)
                    Text(meta.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Color.sdText)
                    Spacer(minLength: 0)
                }
                if let thought = entry.thought, !thought.isEmpty {
                    Text(thought)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.sdText.opacity(0.82))
                        .lineSpacing(1.5)
                        .lineLimit(5)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !parts.args.isEmpty {
                    Text("\(parts.name)  \(parts.args)")
                        .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(Color.sdSecondary)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if entry.shot == true, let image = SDShotCache.shared.image(for: entry) {
                let ratio = sdShotAspectRatio(of: image)
                let thumbW = min(120, 117 * ratio)
                let thumbH = thumbW / ratio
                Button {
                    onTapShot(entry)
                } label: {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: thumbW, height: thumbH)
                        .clipped()
                        .overlay {
                            TouchMarks(touches: entry.touches, size: 13)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .stroke(Color.sdBorder, lineWidth: 0.8)
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看第 \(number) 步的屏幕画面")
            }
        }
        .padding(12)
        .background(Color.sdCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.sdBorder, lineWidth: 0.8)
        }
    }

    private var parts: (name: String, args: String) { sdToolParts(entry.text) }

    private var meta: (title: String, symbol: String) {
        sdToolMeta(parts.name)
    }
}

func sdToolParts(_ text: String) -> (name: String, args: String) {
    var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if let prefix = s.range(of: "^\\d+\\.\\s*", options: .regularExpression) {
        s.removeSubrange(prefix)
    }
    let comps = s.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true).map(String.init)
    return (comps.first ?? s, comps.count > 1 ? comps[1] : "")
}

func sdToolMeta(_ name: String) -> (title: String, symbol: String) {
    switch name {
    case "tap": return ("轻点屏幕", "hand.tap")
    case "long_press": return ("长按屏幕", "hand.tap")
    case "swipe": return ("滑动屏幕", "hand.draw")
    case "paste", "type": return ("粘贴文字", "doc.on.clipboard")
    case "home": return ("回到主屏幕", "house")
    case "open_app": return ("打开 App", "square.grid.2x2")
    case "ask_user_question": return ("向你确认", "questionmark.bubble")
    case "done": return ("结束任务", "checkmark")
    default: return (name, "terminal")
    }
}

struct TouchMarks: View {
    let touches: [CGPoint]?
    var size: CGFloat = 18
    var tint: Color = .sdAccent

    var body: some View {
        GeometryReader { geo in
            let points = (touches ?? []).map {
                CGPoint(x: $0.x * geo.size.width, y: $0.y * geo.size.height)
            }
            if points.count > 1 {
                Path { path in
                    path.addLines(points)
                }
                .stroke(tint.opacity(0.8), style: StrokeStyle(lineWidth: max(1.5, size / 7), lineCap: .round, lineJoin: .round))
            }
            ForEach(points.indices, id: \.self) { i in
                Circle()
                    .fill(tint.opacity(0.22))
                    .overlay(Circle().stroke(tint, lineWidth: max(1.2, size / 8)))
                    .overlay(Circle().fill(tint).frame(width: max(2.5, size * 0.22), height: max(2.5, size * 0.22)))
                    .frame(width: size, height: size)
                    .position(points[i])
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct ThinkingRow: View {
    var body: some View {
        HStack(spacing: 9) {
            PulsingDots()
            Text("SkyPilot 正在看屏幕，决定下一步…")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color.sdSecondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
    }
}

private struct PulsingDots: View {
    @State private var on = false

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3) { i in
                Circle()
                    .fill(Color.sdSecondary)
                    .frame(width: 5, height: 5)
                    .scaleEffect(on ? 1 : 0.55)
                    .opacity(on ? 0.9 : 0.3)
                    .animation(.easeInOut(duration: 0.65).repeatForever().delay(Double(i) * 0.17), value: on)
            }
        }
        .onAppear { on = true }
    }
}

// MARK: - Live stage

struct LiveStage: View {
    let entries: [ChatEntry]
    let isRunning: Bool
    let finishKind: FinishKind?
    let containerWidth: CGFloat
    let onExpand: () -> Void

    private var shots: [ChatEntry] { entries.filter { $0.shot == true } }
    private var latest: ChatEntry? { shots.last }
    private var stepCount: Int { entries.filter { $0.kind == .step }.count }

    private var caption: String {
        if let thought = latest?.thought, !thought.isEmpty { return thought }
        if let lastStep = latest { return sdToolMeta(sdToolParts(lastStep.text).name).title }
        return isRunning ? "正在准备第一步…" : "这次任务没有留下画面。"
    }

    private var accent: Color {
        switch finishKind {
        case .success: return .sdGreen
        case .failure: return .sdOrange
        case .stopped: return .sdTertiary
        default: return .sdAccent
        }
    }

    /// Match the frame to the screenshot (an iPhone shot is tall; an iPad shot is 4:3 or 3:4).
    /// Until there is a screenshot, use the current window's aspect so the first frame is correct.
    private var previewAspectRatio: CGFloat {
        if let latest, let image = SDShotCache.shared.image(for: latest) {
            return sdShotAspectRatio(of: image)
        }
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        if let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first {
            let size = window.bounds.size
            if size.width > 0, size.height > 0 {
                return max(0.2, min(3.0, size.width / size.height))
            }
        }
        return 9.0 / 19.5
    }

    var body: some View {
        let inner = containerWidth - 28
        let aspect = previewAspectRatio
        // Landscape/portrait iPad screenshots use the extra room; keep portrait phone shots at
        // the original compact size so the side text still fits.
        let maxCanvasW: CGFloat = inner > 500 && aspect > 0.65 ? 300 : 216
        let canvasW = min(maxCanvasW, max(142, inner - 12 - 104))
        let sideW = max(84, inner - canvasW - 12)
        let canvasH = canvasW / aspect

        HStack(alignment: .top, spacing: 12) {
            Button(action: onExpand) {
                PhonePreview(shot: latest, isRunning: isRunning, width: canvasW, height: canvasH)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("展开\(isRunning ? "实时" : "最后")画面")

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(accent)
                        .frame(width: 5.5, height: 5.5)
                    Text(isRunning ? "LIVE" : "SCREEN")
                        .font(.system(size: 10.5, weight: .bold))
                        .tracking(0.7)
                        .foregroundStyle(accent)
                }
                Text(isRunning ? "实时画面" : "最后画面")
                    .font(.system(size: 18, weight: .semibold))
                    .tracking(-0.4)
                    .foregroundStyle(Color.sdText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text("步骤 \(stepCount)")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.sdSecondary)
                Text(caption)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.sdSecondary)
                    .lineSpacing(1.5)
                    .lineLimit(5)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                Button(action: onExpand) {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("放大")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(Color.sdText)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .background(Color.sdCard, in: Capsule())
                    .overlay(Capsule().stroke(Color.sdBorder, lineWidth: 0.8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("放大画面")
            }
            .frame(width: sideW, alignment: .topLeading)
            .frame(minHeight: canvasH, alignment: .topLeading)
        }
        .padding(14)
        .background(Color.sdSurface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(Color.sdHairline, lineWidth: 0.9)
        }
    }
}

private struct PhonePreview: View {
    let shot: ChatEntry?
    let isRunning: Bool
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        // An iPad screen in landscape is much shorter than an iPhone; use a subtler corner so
        // it reads as a tablet rather than a stretched phone frame.
        let isTabletLike = width / max(height, 1) > 0.65
        let corner = isTabletLike ? min(width, height) * 0.085 : width * 0.145
        let innerCorner = isTabletLike ? min(width, height) * 0.07 : width * 0.115
        ZStack {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(Color.black)
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .stroke(Color.white.opacity(0.16), lineWidth: 1)

            if let shot, let image = SDShotCache.shared.image(for: shot) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: width - 7, height: height - 7)
                    .overlay {
                        TouchMarks(touches: shot.touches, size: max(11, width * 0.075))
                    }
                    .clipShape(RoundedRectangle(cornerRadius: innerCorner, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: innerCorner, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.sdSurfaceStrong, Color.sdSurface],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: width - 7, height: height - 7)
                    .overlay {
                        VStack(spacing: 8) {
                            SkydiveMark(size: max(30, width * 0.25))
                            Text(isRunning ? "正在取回画面…" : "没有画面")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Color.sdSecondary)
                        }
                    }
            }
        }
        .frame(width: width, height: height)
        .shadow(color: Color.black.opacity(0.18), radius: 14, x: 0, y: 8)
    }
}

private struct QuestionCard: View {
    let question: String
    let stop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Image(systemName: "questionmark.bubble.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.sdAccent)
                Text("SkyPilot 想确认一下")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.sdSecondary)
                Spacer(minLength: 4)
                Button(action: stop) {
                    Text("停止")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.sdSecondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.sdCard, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("停止任务")
            }
            Text(question)
                .font(.system(size: 14.5))
                .foregroundStyle(Color.sdText)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.sdAccentSoft, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.sdAccent.opacity(0.24), lineWidth: 0.9)
        }
    }
}

private struct EndActions: View {
    let finishKind: FinishKind
    let onNewTask: () -> Void
    let onRetry: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if finishKind == .success {
                Button(action: onNewTask) { primaryLabel("新任务", symbol: "plus") }
                    .buttonStyle(.plain)
                Button(action: onRetry) { secondaryLabel("再运行一次", symbol: "arrow.clockwise") }
                    .buttonStyle(.plain)
            } else {
                Button(action: onRetry) { primaryLabel("再试一次", symbol: "arrow.clockwise") }
                    .buttonStyle(.plain)
                Button(action: onNewTask) { secondaryLabel("新任务", symbol: "plus") }
                    .buttonStyle(.plain)
            }
        }
    }

    private func primaryLabel(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Color.sdBackground)
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background(Color.sdText, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
    }

    private func secondaryLabel(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Color.sdText)
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background(Color.sdCard, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .stroke(Color.sdBorder, lineWidth: 0.9)
            }
    }
}

// MARK: - Screenshot viewers

/// Displayed screenshot aspect ratio, clamped against odd/corrupt images.
private func sdShotAspectRatio(of image: UIImage) -> CGFloat {
    let width = image.size.width
    let height = image.size.height
    guard width > 0, height > 0 else { return 9.0 / 19.5 }
    return max(0.2, min(3.0, width / height))
}

@MainActor
final class SDShotCache {
    static let shared = SDShotCache()
    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 36
        cache.totalCostLimit = 72 * 1024 * 1024
    }

    func image(for entry: ChatEntry) -> UIImage? {
        let key = entry.id.uuidString as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let image = UIImage(contentsOfFile: entry.shotURL.path) else { return nil }
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        cache.setObject(image, forKey: key, cost: cost)
        return image
    }
}

struct LiveScreenViewer: View {
    @ObservedObject var agent: PhoneAgent
    let runID: UUID
    @Environment(\.dismiss) private var dismiss

    private var entries: [ChatEntry] { sdEntries(for: runID, agent: agent) }
    private var shots: [ChatEntry] { entries.filter { $0.shot == true } }
    private var latest: ChatEntry? { shots.last }
    private var isLive: Bool { agent.isRunning && agent.liveRun?.id == runID }
    private var stepCount: Int { entries.filter { $0.kind == .step }.count }

    private var caption: String? {
        if let thought = latest?.thought, !thought.isEmpty { return thought }
        if let entry = entries.last(where: { $0.kind == .assistant }), !entry.text.isEmpty { return entry.text }
        return nil
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Circle().fill(isLive ? Color.sdAccent : Color.sdGreen).frame(width: 6, height: 6)
                            Text(isLive ? "实时画面" : "最后画面")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(Color.white)
                        }
                        Text(isLive ? "SkyPilot 正在操作 · 步骤 \(stepCount)" : "已结束 · 共 \(stepCount) 步")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.55))
                    }
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Color.white)
                            .frame(width: 38, height: 38)
                            .background(Color.white.opacity(0.12), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭画面")
                }
                .padding(.horizontal, 20)
                .padding(.top, 10)

                if let latest {
                    ShotAspectImage(shot: latest)
                        .padding(.horizontal, 16)
                } else {
                    VStack(spacing: 12) {
                        Spacer()
                        SkydiveMark(size: 56)
                        Text(isLive ? "正在取回第一帧画面…" : "这次任务没有留下画面")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.65))
                        Spacer()
                    }
                }

                if let caption {
                    Text(caption)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.white.opacity(0.6))
                        .lineSpacing(2)
                        .lineLimit(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 22)
                        .padding(.bottom, 8)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

struct ShotPager: View {
    let shots: [ChatEntry]
    @State private var selection: UUID
    @Environment(\.dismiss) private var dismiss

    init(shots: [ChatEntry], initial: UUID) {
        self.shots = shots
        _selection = State(initialValue: initial)
    }

    private var index: Int { shots.firstIndex(where: { $0.id == selection }) ?? 0 }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    if shots.count <= 18 {
                        HStack(spacing: 5) {
                            ForEach(shots.indices, id: \.self) { i in
                                Circle()
                                    .fill(Color.white.opacity(i == index ? 1 : 0.25))
                                    .frame(width: 6, height: 6)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(Color.white.opacity(0.08), in: Capsule())
                    } else {
                        Text("\(index + 1) / \(shots.count)")
                            .font(.footnote.monospacedDigit().bold())
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(Color.white.opacity(0.08), in: Capsule())
                    }
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Color.white)
                            .frame(width: 38, height: 38)
                            .background(Color.white.opacity(0.12), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭画面")
                }
                .padding(.horizontal, 20)
                .padding(.top, 10)

                TabView(selection: $selection) {
                    ForEach(shots) { shot in
                        VStack(spacing: 12) {
                            ShotAspectImage(shot: shot)
                                .padding(.horizontal, 18)
                            Text(shot.text)
                                .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                                .foregroundStyle(Color.white.opacity(0.6))
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 24)
                        }
                        .padding(.bottom, 18)
                        .tag(shot.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// Aspect-fit screenshot filling the space it is given, with touch markers in the right place.
struct ShotAspectImage: View {
    let shot: ChatEntry

    var body: some View {
        GeometryReader { geo in
            if let image = SDShotCache.shared.image(for: shot) {
                let ratio = image.size.width / max(image.size.height, 1)
                let w = min(geo.size.width, geo.size.height * ratio)
                let h = w / ratio
                Image(uiImage: image)
                    .resizable()
                    .frame(width: w, height: h)
                    .overlay {
                        TouchMarks(touches: shot.touches, size: max(14, min(w, h) * 0.06))
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 28, style: .continuous)
                            .stroke(Color.white.opacity(0.14), lineWidth: 0.8)
                    }
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "photo")
                        .font(.system(size: 24, weight: .medium))
                    Text("画面已不可用")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(Color.white.opacity(0.5))
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
            }
        }
    }
}
