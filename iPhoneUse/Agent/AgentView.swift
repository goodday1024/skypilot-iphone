import SwiftUI
import UIKit

/// SkyPilot's home. One screen for starting a task and seeing recent runs, a slide-over
/// workspace drawer, and a task page that shows the real phone screen and the live action log.
struct AgentView: View {
    @ObservedObject private var agent = PhoneAgent.shared
    @ObservedObject private var connection = Connection.shared
    @ObservedObject private var llm = LLMSettings.shared

    @State private var screen: Screen = .home
    @State private var menuOpen = false
    @State private var showSettings = false
    @State private var showShortcutsGuide = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private enum Screen: Hashable {
        case home
        case thread(UUID)
    }

    /// On a regular-width iPad (including full-screen landscape) the workspace sidebar is
    /// persistent and the main column is capped for readability. Compact presentations
    /// (iPhone, iPad Split View) keep the original phone layout.
    private var usesPadLayout: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .regular
    }

    var body: some View {
        GeometryReader { geo in
            if usesPadLayout {
                ipadLayout(geo: geo)
            } else {
                phoneLayout(geo: geo)
            }
        }
        .animation(.snappy(duration: 0.25), value: screen)
        .onChange(of: horizontalSizeClass) { _, _ in
            setMenu(false)
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
                .presentationSizing(.page)
        }
        .sheet(isPresented: $showShortcutsGuide) {
            NavigationStack {
                ShortcutsGuideView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { showShortcutsGuide = false }
                        }
                    }
            }
        }
        .onChange(of: showSettings) { _, showing in
            if !showing { Task { await connection.connect() } }
        }
        .onOpenURL { url in
            if CellularShortcut.handle(url) { return }
            if ["skydive", "iphoneuse"].contains(url.scheme ?? ""), url.host() == "settings" {
                showShortcutsGuide = false
                setMenu(false)
                showSettings = true
                return
            }
            guard let linked = DeepLink.prompt(from: url), !agent.isRunning else { return }
            showSettings = false
            showShortcutsGuide = false
            setMenu(false)
            startTask(linked)
        }
        .task {
            let launchArgs = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
            #if DEBUG
            if launchArgs["startRoute"] as? String == "settings" {
                showSettings = true
                return
            }
            if UserDefaults.standard.bool(forKey: "demoChat") {
                agent.runDemo()
                if let id = agent.liveRun?.id ?? agent.history.first?.id {
                    screen = .thread(id)
                }
                return
            }
            #endif

            await connection.connect()

            // Test hooks: `simctl launch ... -agentScript "..."` or `-agentPrompt "..."`.
            guard !agent.isRunning, agent.log.isEmpty else { return }
            if let script = launchArgs["agentScript"] as? String {
                agent.runScript(script)
            } else if let standby = launchArgs["promoStandby"] as? String, !standby.isEmpty {
                // Promo capture helper: enter 待命, wait, inject a transcript through the same
                // receiveVoice path as the microphone, then let the task run and exit by voice.
                agent.enterStandby()
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(5))
                    PhoneAgent.shared.receiveVoice(standby)
                    try? await Task.sleep(for: .seconds(1))
                    for _ in 0..<150 {
                        if PhoneAgent.shared.isRunning { break }
                        try? await Task.sleep(for: .seconds(1))
                    }
                    for _ in 0..<240 {
                        if !PhoneAgent.shared.isRunning { break }
                        try? await Task.sleep(for: .seconds(1))
                    }
                    try? await Task.sleep(for: .seconds(3))
                    if PhoneAgent.shared.isStandby { PhoneAgent.shared.receiveVoice("结束本次任务") }
                }
            } else if let auto = launchArgs["agentPrompt"] as? String, !auto.isEmpty {
                startTask(auto)
                if let voice = launchArgs["promoVoice"] as? String,
                   let separator = voice.firstIndex(of: "|"), let delay = Double(voice[..<separator]) {
                    // Promo capture helper: feed a second line through the real voice-entry path
                    // at a chosen moment so the task is visibly steered mid-run.
                    let text = String(voice[voice.index(after: separator)...])
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(delay))
                        PhoneAgent.shared.receiveVoice(text)
                    }
                }
            }
        }
    }

    private func phoneLayout(geo: GeometryProxy) -> some View {
        ZStack(alignment: .leading) {
            Color.sdBackground.ignoresSafeArea()
            mainPane(width: geo.size.width, showsMenuButton: true, openMenu: { setMenu(true) })

            if menuOpen {
                SidebarOverlay(
                    agent: agent,
                    connection: connection,
                    llm: llm,
                    width: min(max(geo.size.width * 0.84, 300), 354),
                    selectedRunID: currentThreadID,
                    close: { setMenu(false) },
                    newTask: { handleNewTask() },
                    openRun: { id in
                        setMenu(false)
                        openRun(id)
                    },
                    openSettings: {
                        setMenu(false)
                        showSettings = true
                    },
                    openShortcuts: {
                        setMenu(false)
                        showShortcutsGuide = true
                    }
                )
                .zIndex(10)
                .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.28), value: menuOpen)
    }

    private func ipadLayout(geo: GeometryProxy) -> some View {
        let sidebarWidth: CGFloat = min(330, max(280, geo.size.width * 0.26))
        let contentWidth = min(820, max(0, geo.size.width - sidebarWidth))
        return HStack(spacing: 0) {
            SidebarOverlay(
                agent: agent,
                connection: connection,
                llm: llm,
                width: sidebarWidth,
                selectedRunID: currentThreadID,
                close: {},
                newTask: { handleNewTask() },
                openRun: { openRun($0) },
                openSettings: { showSettings = true },
                openShortcuts: { showShortcutsGuide = true },
                persistent: true
            )
            .frame(width: sidebarWidth)

            ZStack {
                Color.sdBackground.ignoresSafeArea()
                mainPane(width: contentWidth, showsMenuButton: false, openMenu: {})
                    .frame(width: contentWidth)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.sdBackground.ignoresSafeArea())
    }

    @ViewBuilder
    private func mainPane(width: CGFloat, showsMenuButton: Bool, openMenu: @escaping () -> Void) -> some View {
        switch screen {
        case .home:
            HomeScreen(
                agent: agent,
                connection: connection,
                llm: llm,
                openMenu: openMenu,
                openSettings: { showSettings = true },
                openRun: { openRun($0) },
                startRun: { startTask($0) },
                showsMenuButton: showsMenuButton
            )
        case .thread(let id):
            TaskThreadView(
                agent: agent,
                llm: llm,
                runID: id,
                width: width,
                onBack: { withAnimation(.snappy(duration: 0.25)) { screen = .home } },
                onNewTask: { handleNewTask() },
                onRetry: { startTask($0) }
            )
        }
    }

    private var currentThreadID: UUID? {
        if case .thread(let id) = screen { return id }
        return nil
    }

    private func setMenu(_ open: Bool) {
        withAnimation(.snappy(duration: 0.28)) { menuOpen = open }
    }

    private func openRun(_ id: UUID) {
        withAnimation(.snappy(duration: 0.25)) { screen = .thread(id) }
    }

    /// Starts a fresh run (history is per-run, like the upstream agent). The new run is created
    /// synchronously, so its page opens before the first network call returns.
    private func startTask(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !agent.isRunning else { return }
        setMenu(false)
        agent.run(prompt: text)
        if let id = agent.liveRun?.id {
            withAnimation(.snappy(duration: 0.25)) { screen = .thread(id) }
        }
    }

    private func handleNewTask() {
        setMenu(false)
        if agent.isRunning, let id = agent.liveRun?.id {
            openRun(id)
        } else {
            withAnimation(.snappy(duration: 0.25)) { screen = .home }
        }
    }
}

// MARK: - Home

private enum TaskFilter: String, CaseIterable, Identifiable {
    case all, active, done

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return "全部"
        case .active: return "进行中"
        case .done: return "已结束"
        }
    }
}

private struct Suggestion: Identifiable {
    let id = UUID()
    let symbol: String
    let tint: Color
    let text: String
}

private enum SetupStatus {
    case done, working, todo
}

private struct HomeScreen: View {
    @ObservedObject var agent: PhoneAgent
    @ObservedObject var connection: Connection
    @ObservedObject var llm: LLMSettings
    let openMenu: () -> Void
    let openSettings: () -> Void
    let openRun: (UUID) -> Void
    let startRun: (String) -> Void
    var showsMenuButton = true

    @State private var prompt = ""
    @State private var filter: TaskFilter = .all
    @State private var searching = false
    @State private var searchText = ""
    @FocusState private var searchFocused: Bool

    private static let suggestions: [Suggestion] = [
        Suggestion(symbol: "gearshape.fill", tint: .sdAccent, text: "打开设置，把外观切到深色"),
        Suggestion(symbol: "note.text", tint: .sdOrange, text: "在备忘录里记下：周末买牛奶和咖啡"),
        Suggestion(symbol: "timer", tint: .sdGreen, text: "打开时钟，设一个 10 分钟计时器"),
        Suggestion(symbol: "cloud.sun.fill", tint: .sdAccent, text: "打开天气，看看今天要不要带伞"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            header

            if searching {
                searchField
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                    .transition(.opacity)
            } else {
                filterBar
                    .padding(.bottom, 2)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    hero
                        .padding(.top, 4)

                    if needsSetup {
                        setupCard
                    } else {
                        connectedStrip
                    }

                    if agent.isStandby || !agent.isRunning {
                        standbyPanel
                    }

                    if !searching, filter == .all, !agent.isRunning {
                        suggestionsSection
                    }

                    tasksSection
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 20)
            }
            .scrollDismissesKeyboard(.interactively)

            bottomArea
        }
        .background(Color.sdBackground.ignoresSafeArea())
        .onChange(of: searching) { _, on in
            if on {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { searchFocused = true }
            }
        }
    }

    // MARK: Header and filters

    private var header: some View {
        HStack(spacing: 0) {
            if showsMenuButton {
                SDCircleButton(symbol: "line.3.horizontal", label: "打开侧边栏", action: openMenu)
            } else {
                Color.clear.frame(width: 42, height: 42)
            }
            Spacer()
            Button(action: openMenu) {
                HStack(spacing: 4) {
                    Text("SkyPilot")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.sdText)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(Color.sdTertiary)
                        .padding(.top, 1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("SkyPilot 工作区")
            Spacer()
            SDCircleButton(symbol: searching ? "xmark" : "magnifyingglass", label: searching ? "关闭搜索" : "搜索任务") {
                withAnimation(.snappy(duration: 0.22)) {
                    searching.toggle()
                    if !searching { searchText = "" }
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
    }

    private var filterBar: some View {
        HStack(spacing: 7) {
            ForEach(TaskFilter.allCases) { item in
                Button {
                    withAnimation(.easeOut(duration: 0.18)) { filter = item }
                } label: {
                    Text(item.title)
                        .font(.system(size: 13, weight: filter == item ? .semibold : .medium))
                        .foregroundStyle(filter == item ? Color.sdText : Color.sdSecondary)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 7)
                        .background(filter == item ? Color.sdSurfaceStrong : Color.clear, in: Capsule())
                        .overlay {
                            if filter == item {
                                Capsule().stroke(Color.sdHairline, lineWidth: 0.8)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(filter == item ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.sdSecondary)
            TextField("搜索任务", text: $searchText)
                .font(.system(size: 14.5))
                .foregroundStyle(Color.sdText)
                .tint(Color.sdAccent)
                .focused($searchFocused)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.sdTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(Color.sdSurface, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(Color.sdBorder, lineWidth: 0.8)
        }
    }

    // MARK: Hero, setup and suggests

    private var hero: some View {
        HStack(alignment: .center, spacing: 12) {
            SkydiveMark(size: 52)
                .shadow(color: Color.sdAccent.opacity(0.22), radius: 12, x: 0, y: 5)
            VStack(alignment: .leading, spacing: 4) {
                Text("你的 \(sdDeviceName)，听你指挥。")
                    .font(.system(size: 21, weight: .bold))
                    .tracking(-0.6)
                    .foregroundStyle(Color.sdText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text("在真实的 App 里，每一步都看最新画面；随时补充要求，它立刻调整。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.sdSecondary)
                    .lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }

    private var isPhoneReady: Bool {
        if case .ready = connection.step { return true }
        return false
    }

    private var isPhoneWorking: Bool {
        if case .working = connection.step { return true }
        return false
    }

    private var phoneNeedsSetup: Bool { !isPhoneReady }
    private var modelNeedsSetup: Bool { llm.problem != nil }
    private var needsSetup: Bool { phoneNeedsSetup || modelNeedsSetup }
    private var setupStepsLeft: Int { (phoneNeedsSetup ? 1 : 0) + (modelNeedsSetup ? 1 : 0) }

    private var phoneDetail: String {
        if !connection.hasPairingFile { return "导入配对文件" }
        switch connection.step {
        case .idle: return "尚未连接"
        case .working(let message): return sdLocalizedConnectionMessage(message)
        case .ready: return "已连接本机"
        case .failed: return "连接失败，点按查看"
        }
    }

    private var setupCard: some View {
        Button(action: openSettings) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 7) {
                    Text(setupStepsLeft > 0 ? "开始前，还差 \(setupStepsLeft) 步" : "已准备就绪")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.sdText)
                    Spacer()
                    HStack(spacing: 3) {
                        Text("去设置")
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.sdSecondary)
                }

                SetupRow(
                    symbol: "cpu",
                    title: "模型 API Key",
                    detail: modelNeedsSetup ? "连接一个支持视觉与工具调用的模型" : llm.model,
                    status: modelNeedsSetup ? .todo : .done
                )
                SetupRow(
                    symbol: "iphone.gen3",
                    title: "此 \(sdDeviceName) 的连接",
                    detail: phoneDetail,
                    status: isPhoneReady ? .done : (isPhoneWorking ? .working : .todo)
                )
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.sdSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(Color.sdHairline, lineWidth: 0.9)
            }
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("开始前还差 \(setupStepsLeft) 步，点按打开设置")
    }

    private var connectedStrip: some View {
        HStack(spacing: 6) {
            Circle().fill(Color.sdGreen).frame(width: 6, height: 6)
            Text("已连接此 \(sdDeviceName)")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.sdSecondary)
            Text("·")
                .foregroundStyle(Color.sdTertiary)
            Text(llm.model)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.sdTertiary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .padding(.top, -5)
    }

    private var standbyDetail: String {
        if agent.isStandbyStarting { return "正在回到主屏幕并开启监听…" }
        if agent.isStandby {
            if agent.isRunning { return "正在执行上一条要求 · 可以随时补充；说「结束本次任务」退出" }
            return "已回到主屏幕，直接说出要求；可随时补充，说「结束本次任务」退出。"
        }
        if llm.backgroundListeningEnabled && llm.earlyVoiceActions && llm.voiceConfig?.realtimeURL != nil {
            return "开启后回到主屏幕。试着说「打开备忘录，然后找一下昨天的笔记」，说话时就能先打开应用。"
        }
        return "开启后回到主屏幕，持续等你开口。没有要求时不调用模型。"
    }

    private var standbyPanel: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                Image(systemName: agent.isStandby ? "waveform.badge.mic" : "waveform")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(agent.isStandby ? Color.sdAccent : Color.sdSecondary)
                    .frame(width: 32, height: 32)
                    .background(agent.isStandby ? Color.sdAccentSoft : Color.sdSurface,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(agent.isStandby ? "待命中" : "待命")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.sdText)
                    Text(standbyDetail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.sdSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                if agent.isStandbyStarting {
                    ProgressView().controlSize(.small)
                } else {
                    Button {
                        if agent.isStandby { agent.leaveStandby() } else { agent.enterStandby() }
                    } label: {
                        Text(agent.isStandby ? "结束" : "开启")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(agent.isStandby ? Color.sdText : Color.sdBackground)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 7)
                            .background(agent.isStandby ? Color.sdSurfaceStrong : Color.sdText, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(agent.isStandby ? "结束待命模式" : "开启待命模式")
                }
            }
            if let notice = agent.standbyNotice {
                Text(notice)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.sdOrange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.sdCard, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 17, style: .continuous)
                .stroke(agent.isStandby ? Color.sdAccent.opacity(0.32) : Color.sdBorder, lineWidth: 0.85)
        }
    }

    private var suggestionsSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            SDSectionTitle(title: "试试看", trailing: "轻点即可开始")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Self.suggestions) { suggestion in
                        Button {
                            startFromHome(suggestion.text)
                        } label: {
                            SuggestionCard(suggestion: suggestion)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("试试：\(suggestion.text)")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 2)
            }
            .padding(.horizontal, -16)
        }
    }

    // MARK: Task list

    private var filteredTasks: [RunRecord] {
        var list = agent.history

        if searching {
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !query.isEmpty {
                list = list.filter {
                    $0.prompt.lowercased().contains(query)
                        || $0.outcome.lowercased().contains(query)
                        || ($0.entries ?? []).contains(where: { $0.text.lowercased().contains(query) || ($0.thought ?? "").lowercased().contains(query) })
                }
            }
        } else {
            switch filter {
            case .all: break
            case .active: list = list.filter { $0.isInProgress }
            case .done: list = list.filter { !$0.isInProgress }
            }
        }
        return list
    }

    private var tasksSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            SDSectionTitle(
                title: searching ? "搜索结果" : (filter == .all ? "最近任务" : filter.title),
                trailing: "\(filteredTasks.count)"
            )

            if filteredTasks.isEmpty {
                emptyTasks
            } else {
                LazyVStack(spacing: 9) {
                    ForEach(filteredTasks) { run in
                        TaskRow(
                            run: run,
                            isRetryDisabled: agent.isRunning,
                            onOpen: { openRun(run.id) },
                            onRetry: { startFromHome(run.prompt) },
                            onDelete: { agent.deleteRun(run.id) }
                        )
                    }
                }
            }
        }
    }

    private var emptyTasks: some View {
        VStack(spacing: 9) {
            Image(systemName: searching ? "magnifyingglass" : (filter == .active ? "bolt.horizontal.circle" : "tray"))
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(Color.sdTertiary)
            Text(searching ? (searchText.isEmpty ? "输入关键词搜索任务" : "没有匹配的任务") : emptyText)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.sdSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .background(Color.sdSurface.opacity(0.5), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var emptyText: String {
        switch filter {
        case .all: return "还没有任务。写下第一句，让 SkyPilot 开始操作。"
        case .active: return "现在没有正在进行的任务。"
        case .done: return "结束的任务会出现在这里。"
        }
    }

    // MARK: Composer / active run

    @ViewBuilder
    private var bottomArea: some View {
        if agent.isRunning, let live = agent.liveRun {
            RunningDock(
                run: live,
                stepCount: agent.entries.filter { $0.kind == .step }.count,
                open: { openRun(live.id) }
            )
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 8)
            .background(Color.sdBackground.ignoresSafeArea(edges: .bottom))
        } else {
            SDComposer(
                text: $prompt,
                placeholder: needsSetup ? "先完成设置，然后告诉 SkyPilot…" : "告诉 SkyPilot 要做什么…",
                voiceEnabled: llm.voiceAvailable,
                onSubmit: { value in
                    if needsSetup {
                        openSettings()
                    } else {
                        prompt = ""
                        startRun(value)
                    }
                }
            )
            .padding(.horizontal, 16)
            .padding(.top, 7)
            .padding(.bottom, 8)
            .background(Color.sdBackground.ignoresSafeArea(edges: .bottom))
        }
    }

    private func startFromHome(_ text: String) {
        guard !agent.isRunning else { return }
        if needsSetup {
            prompt = text
            openSettings()
        } else {
            startRun(text)
        }
    }
}

private struct SetupRow: View {
    let symbol: String
    let title: String
    let detail: String
    let status: SetupStatus

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.sdSecondary)
                .frame(width: 29, height: 29)
                .background(Color.sdCard, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(Color.sdHairline, lineWidth: 0.7)
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Color.sdText)
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.sdSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 4)
            switch status {
            case .done:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(Color.sdGreen)
            case .working:
                ProgressView().controlSize(.mini)
            case .todo:
                Image(systemName: "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.sdTertiary)
            }
        }
    }
}

private struct SuggestionCard: View {
    let suggestion: Suggestion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: suggestion.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(suggestion.tint)
                    .frame(width: 29, height: 29)
                    .background(suggestion.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(Color.sdTertiary)
            }
            Text(suggestion.text)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.sdText)
                .lineSpacing(1.5)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(width: 172, height: 106, alignment: .topLeading)
        .background(Color.sdCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.sdBorder, lineWidth: 0.8)
        }
    }
}

private struct TaskRow: View {
    let run: RunRecord
    let isRetryDisabled: Bool
    let onOpen: () -> Void
    let onRetry: () -> Void
    let onDelete: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(alignment: .center, spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.sdSurface)
                        .frame(width: 39, height: 39)
                    Image(systemName: run.stateSymbol)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(run.stateTint)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(sdTaskTitle(run.prompt, limit: 28))
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(Color.sdText)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 5) {
                        Circle().fill(run.stateTint).frame(width: 4.5, height: 4.5)
                        Text(run.stateLabel)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(run.stateTint)
                        Text("·")
                            .foregroundStyle(Color.sdTertiary)
                        Text(sdRelativeTime(run.date))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.sdTertiary)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color.sdTertiary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.sdCard, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .stroke(Color.sdBorder, lineWidth: 0.85)
            }
            .contentShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("打开任务", systemImage: "arrow.up.right.square") { onOpen() }
            Button("再运行一次", systemImage: "arrow.clockwise") { onRetry() }
                .disabled(isRetryDisabled)
            Divider()
            Button("删除任务", systemImage: "trash", role: .destructive) { onDelete() }
                .disabled(run.isLive)
        }
    }
}

private struct RunningDock: View {
    let run: RunRecord
    let stepCount: Int
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 11) {
                ZStack {
                    Circle().fill(Color.sdAccentSoft).frame(width: 40, height: 40)
                    SkydiveMark(size: 34)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Circle().fill(Color.sdAccent).frame(width: 5, height: 5)
                        Text("实时观察中 · 步骤 \(stepCount)")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color.sdAccent)
                    }
                    Text(sdTaskTitle(run.prompt, limit: 25))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.sdText)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.sdSecondary)
            }
            .padding(11)
            .background(Color.sdCard, in: RoundedRectangle(cornerRadius: 19, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 19, style: .continuous)
                    .stroke(Color.sdAccent.opacity(0.22), lineWidth: 0.9)
            }
            .contentShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("查看正在操作的任务")
    }
}

private func sdRelativeTime(_ date: Date) -> String {
    let seconds = max(0, Date().timeIntervalSince(date))
    if seconds < 60 { return "刚刚" }
    if seconds < 3600 { return "\(Int(seconds / 60)) 分钟前" }
    if seconds < 86_400 { return "\(Int(seconds / 3600)) 小时前" }
    if seconds < 7 * 86_400 { return "\(Int(seconds / 86_400)) 天前" }
    return date.formatted(date: .numeric, time: .omitted)
}

// MARK: - Sidebar

private struct SidebarOverlay: View {
    @ObservedObject var agent: PhoneAgent
    @ObservedObject var connection: Connection
    @ObservedObject var llm: LLMSettings
    let width: CGFloat
    let selectedRunID: UUID?
    let close: () -> Void
    let newTask: () -> Void
    let openRun: (UUID) -> Void
    let openSettings: () -> Void
    let openShortcuts: () -> Void
    var persistent = false

    private var isPhoneReady: Bool {
        if case .ready = connection.step { return true }
        return false
    }

    private var phoneDetail: String {
        switch connection.step {
        case .idle: return connection.hasPairingFile ? "尚未连接" : "需要导入配对文件"
        case .working(let message): return sdLocalizedConnectionMessage(message)
        case .ready: return "已连接，可以开始"
        case .failed: return "连接失败 · 点按查看"
        }
    }

    private var modelDetail: String {
        if let problem = llm.problem { return problem }
        return "\(llm.provider.title) · \(llm.model)"
    }

    var body: some View {
        if persistent {
            panel
        } else {
            ZStack(alignment: .leading) {
                Color.black.opacity(0.38)
                    .contentShape(Rectangle())
                    .onTapGesture { close() }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("关闭侧边栏")
                panel
            }
            .ignoresSafeArea()
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                SkydiveMark(size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text("SkyPilot")
                        .font(.system(size: 21, weight: .bold))
                        .tracking(-0.5)
                        .foregroundStyle(Color.sdText)
                    Text("\(sdDeviceName) 工作区")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.sdSecondary)
                }
                Spacer()
                if !persistent {
                    Button(action: close) {
                        Image(systemName: "xmark")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(Color.sdText)
                            .frame(width: 36, height: 36)
                            .background(Color.sdCard, in: Circle())
                            .overlay(Circle().stroke(Color.sdBorder, lineWidth: 0.8))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭侧边栏")
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, persistent ? 18 : 60)
            .padding(.bottom, 16)

                Button(action: newTask) {
                    HStack(spacing: 9) {
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 14, weight: .semibold))
                        Text("新任务")
                            .font(.system(size: 14, weight: .semibold))
                        Spacer()
                        if agent.isRunning {
                            Text("查看进行中")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Color.sdSecondary)
                        }
                    }
                    .foregroundStyle(Color.sdText)
                    .padding(.horizontal, 12)
                    .frame(height: 42)
                    .background(Color.sdCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Color.sdBorder, lineWidth: 0.8)
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.bottom, 16)

                SDSectionTitle(title: "最近", trailing: "\(agent.history.count)")
                    .padding(.horizontal, 20)
                    .padding(.bottom, 4)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if agent.history.isEmpty {
                            Text("还没有任务")
                                .font(.system(size: 13))
                                .foregroundStyle(Color.sdSecondary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 14)
                        } else {
                            ForEach(agent.history.prefix(40)) { run in
                                Button {
                                    openRun(run.id)
                                } label: {
                                    HStack(spacing: 8) {
                                        Circle()
                                            .fill(run.stateTint)
                                            .frame(width: 5, height: 5)
                                        Text(sdTaskTitle(run.prompt, limit: 27))
                                            .font(.system(size: 13.5, weight: selectedRunID == run.id ? .semibold : .medium))
                                            .foregroundStyle(Color.sdText)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                        Spacer(minLength: 2)
                                        if selectedRunID == run.id {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 9, weight: .bold))
                                                .foregroundStyle(Color.sdSecondary)
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 9)
                                    .background(
                                        selectedRunID == run.id ? Color.sdSurfaceStrong : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                }
                .frame(maxHeight: .infinity)

                VStack(spacing: 0) {
                    SidebarStatusRow(
                        symbol: "iphone.gen3",
                        title: "此 \(sdDeviceName)",
                        detail: phoneDetail,
                        tint: isPhoneReady ? .sdGreen : .sdOrange,
                        action: openSettings
                    )
                    Rectangle()
                        .fill(Color.sdHairline)
                        .frame(height: 0.7)
                        .padding(.leading, 36)
                    SidebarStatusRow(
                        symbol: "cpu",
                        title: "模型",
                        detail: modelDetail,
                        tint: llm.problem == nil ? .sdGreen : .sdOrange,
                        action: openSettings
                    )
                    Rectangle()
                        .fill(Color.sdHairline)
                        .frame(height: 0.7)
                        .padding(.leading, 36)
                    Button(action: openShortcuts) {
                        HStack(spacing: 9) {
                            Image(systemName: "link")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Color.sdSecondary)
                                .frame(width: 24)
                            Text("快捷指令与 Deep Link")
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(Color.sdText)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(Color.sdTertiary)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 39)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.vertical, 4)
                .background(Color.sdCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color.sdBorder, lineWidth: 0.8)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 10)

                HStack(spacing: 9) {
                    Button(action: openSettings) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.sdText)
                            .frame(width: 34, height: 34)
                            .background(Color.sdCard, in: Circle())
                            .overlay(Circle().stroke(Color.sdBorder, lineWidth: 0.8))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("设置")

                    Text("设置")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.sdText)
                    Spacer()
                    Text("v1.0 · 本机运行")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color.sdTertiary)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 22)
        }
        .frame(width: width, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.sdSidebar)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(Color.sdBorder)
                .frame(width: 0.8)
        }
    }
}

private struct SidebarStatusRow: View {
    let symbol: String
    let title: String
    let detail: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.sdSecondary)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Color.sdText)
                    Text(detail)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.sdSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 2)
                Circle().fill(tint).frame(width: 6, height: 6)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.sdTertiary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
