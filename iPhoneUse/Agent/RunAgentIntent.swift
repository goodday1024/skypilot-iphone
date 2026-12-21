import AppIntents

// Shortcuts / Siri entry point: same as typing the prompt and tapping Run.
// Opens the app because starting a Live Activity and the tunnel need the foreground.
struct RunAgentIntent: AppIntent {
    static let title: LocalizedStringResource = "开始任务"
    static let description = IntentDescription("让 SkyPilot 操作这台 iPhone 完成任务。")
    static let openAppWhenRun = true

    @Parameter(title: "任务内容", requestValueDialog: "要让 SkyPilot 做什么？")
    var prompt: String

    @MainActor
    func perform() async throws -> some IntentResult {
        PhoneAgent.shared.run(prompt: prompt)
        return .result()
    }
}

struct AgentShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RunAgentIntent(),
            phrases: [
                "让 \(.applicationName) 开始任务",
                "让 \(.applicationName) 操作手机",
                "Run \(.applicationName) agent",
                "Ask \(.applicationName)",
            ],
            shortTitle: "开始任务",
            systemImageName: "sparkles"
        )
    }
}
