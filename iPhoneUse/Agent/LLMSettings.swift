//
//  LLMSettings.swift
//  iPhoneUse
//
//  Built-in OpenAI-compatible chat providers (DeepSeek, OpenAI, OpenRouter) plus a custom
//  endpoint. Provider/model picking was originally modeled on esp32-iphone-agent
//  (https://github.com/onehumanbeing/esp32-iphone-agent, MIT).
//

import Foundation
import Security

enum LLMProvider: String, CaseIterable, Identifiable, Sendable {
    case deepSeek, openAI, openRouter, qwenRealtime, custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .deepSeek: return "DeepSeek"
        case .openAI: return "OpenAI（ChatGPT）"
        case .openRouter: return "OpenRouter"
        case .qwenRealtime: return "阿里云百炼"
        case .custom: return "自定义"
        }
    }

    /// The provider's fixed OpenAI-compatible base. Custom uses `LLMSettings.customURL`.
    var baseURL: String {
        switch self {
        case .deepSeek: return "https://api.deepseek.com"
        case .openAI: return "https://api.openai.com/v1"
        case .openRouter: return "https://openrouter.ai/api/v1"
        case .qwenRealtime: return "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .custom: return ""
        }
    }

    var defaultModel: String {
        switch self {
        case .deepSeek: return "deepseek-flash"
        case .openAI: return "gpt-5.4"
        case .openRouter: return "anthropic/claude-haiku-5.5"
        case .qwenRealtime: return "qwen-audio-3.1-realtime-flash"
        case .custom: return "gpt-5.4"
        }
    }

    /// Verified vision + tool-calling models, shown as one-tap buttons under the model row.
    var quickModels: [String] {
        switch self {
        case .deepSeek: return ["deepseek-flash", "deepseek-v4-pro"]
        case .openAI: return ["gpt-5.4"]
        case .openRouter: return ["anthropic/claude-haiku-5.5", "anthropic/claude-sonnet-5.5"]
        case .custom, .qwenRealtime: return []
        }
    }

    var keyURL: URL? {
        switch self {
        case .openAI: return URL(string: "https://platform.openai.com/api-keys")
        case .deepSeek: return URL(string: "https://platform.deepseek.com/api_keys")
        case .openRouter: return URL(string: "https://openrouter.ai/settings/keys")
        case .qwenRealtime: return URL(string: "https://bailian.console.aliyun.com/?apiKey=1#/api-key")
        case .custom: return nil
        }
    }

    var requiresAPIKey: Bool { self != .custom }

    var supportsVoiceTranscription: Bool {
        switch self {
        case .openAI, .openRouter, .custom, .qwenRealtime: return true
        case .deepSeek: return false
        }
    }

    var hint: String {
        switch self {
        case .deepSeek:
            return "在 DeepSeek 开放平台创建 API Key。请选择支持图像输入和工具调用的模型，例如 deepseek-flash 或 deepseek-v4-pro。"
        case .openAI:
            return "ChatGPT 订阅不包含 API 用量，请到 OpenAI Platform 创建 API Key。请选择支持 Chat Completions 工具调用和图像输入的模型，例如 gpt-5.4。"
        case .openRouter:
            return "一个 Key 可使用 Claude、GPT、DeepSeek 等模型。"
        case .qwenRealtime:
            return "阿里云百炼的 Qwen-Audio-Realtime 模型使用 WebSocket 实时流式转写，默认模型为 qwen-audio-3.1-realtime-flash。"
        case .custom:
            return "任意 OpenAI 兼容的 /chat/completions 端点。模型需支持图像输入和工具调用。"
        }
    }

    /// Providers that implement `/chat/completions` for the agent.
    static var chatProviders: [LLMProvider] { [.deepSeek, .openAI, .openRouter, .custom] }
}

/// How much reasoning the chat model may spend on each step.
/// Automatic sends no field at all, so the provider/model default applies.
enum ReasoningEffort: String, CaseIterable, Identifiable, Sendable {
    case automatic, off, low, medium, high, max

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: return "自动"
        case .off: return "关闭"
        case .low: return "低"
        case .medium: return "中"
        case .high: return "高"
        case .max: return "最高"
        }
    }
}

/// What one agent run needs, read once on the main actor.
struct LLMConfig: Sendable {
    var chatURL: URL
    var apiKey: String
    var model: String
    var maxSteps: Int
    var systemPrompt: String
    /// Ask OpenRouter for the fast service tier (faster, pricier) where the model has one.
    var fastTier = false
    var provider: LLMProvider = .deepSeek
    var reasoningEffort: ReasoningEffort = .automatic
}

/// Everything VoiceRecorder needs to make one transcription request.
struct VoiceConfig: Sendable {
    var endpoint: URL
    var apiKey: String
    var model: String
    var language: String
    /// OpenRouter accepts `input_audio` JSON; OpenAI-compatible services use multipart/form-data.
    var usesOpenRouterFormat: Bool
    /// Non-nil for Qwen-Audio-Realtime over DashScope's WebSocket protocol.
    var realtimeURL: URL? = nil
}

@MainActor
final class LLMSettings: ObservableObject {
    static let shared = LLMSettings()
    static let openRouterURL = LLMProvider.openRouter.baseURL
    static let defaultModel = LLMProvider.openRouter.defaultModel
    /// Kept for older helper screens. New UI reads `provider.quickModels`.
    static let quickModels: [(name: String, id: String)] = [
        (name: "Haiku", id: "anthropic/claude-haiku-5.5"),
        (name: "Sonnet", id: "anthropic/claude-sonnet-5.5"),
    ]
    /// Fast OpenRouter transcription models, first is the default.
    static let voiceModels = [
        "openai/whisper-large-v3-turbo",
        "nvidia/parakeet-tdt-0.6b-v3",
        "openai/gpt-4o-mini-transcribe",
        "mistralai/voxtral-mini-transcribe",
        "elevenlabs/scribe-v2",
    ]
    static let voiceLanguages = ["zh", "en", "fr", "es", "de", "it", "pt", "nl", "ja", "ko", "hi", "ar", "ru"]
    /// Languages accepted by the Qwen-Audio-Realtime `input_audio_transcription.language` field.
    nonisolated static let omniModel = "qwen3.5-omni-flash-realtime"
    var canStreamScreen: Bool {
        resolvedVoiceProvider == .qwenRealtime && voiceModel == Self.omniModel
            && earlyVoiceActions && backgroundListeningEnabled && shareVoiceScreen
    }
    static let qwenRealtimeLanguages: Set<String> = [
        "zh", "en", "ja", "ko", "vi", "th", "id", "ar", "fr", "de", "es", "pt", "ru", "it",
    ]
    static let defaultSystemPrompt = """
    You are SkyPilot, operating this iPhone for its owner. Each turn: one short reasoning sentence (task language), then exactly ONE tool. Use pixel coordinates from the latest screenshot; act only on visible, unobscured controls and verify each result. Follow owner instructions added mid-task immediately.

    SAFETY: Ask with ask_user_question and wait for yes before sending/posting/calling, buying/ordering/paying, deleting/clearing, changing account or security settings, installing/removing apps, or granting sensitive permissions. For shopping, never tap Pay/确认支付, never enter card info or use Face ID; stop and report at the order confirmation screen. Never reveal passwords/codes; never bypass a lock screen, secure field, CAPTCHA or anti-bot check. Do not change VPN/time/Find My; never disable SkyPilot's VPN. Allow a permission only if the task truly needs it (prefer 使用 App 时允许); otherwise choose 不允许/稍后 or ask. For update prompts choose 稍后.

    SCREEN: If an alert, ad, permission dialog, banner, loading screen, keyboard or sheet is in front, handle that first. Close ads with X/关闭/跳过/稍后. After a paste action, tap 允许粘贴 if it appears. A loading spinner/blank: call wait(seconds=2) once or twice; if still stuck, go back or reopen that app. Never switch to unrelated apps or Settings just to test whether the phone responds. If the status-bar time is unchanged across two waits, the screenshot may be stale: wait once, then ask the owner instead of changing apps.

    NAVIGATION: Prefer open_app(name) using the display name (设置, 备忘录, 淘宝, 抖音…). Use the app's visible Back/chevron/取消/关闭/Done; iOS has no universal back button. Swipe inside content (finger up reveals lower content). Don't start swipes at the top edge, bottom home indicator or side edges. If the keyboard covers a control, scroll or dismiss the keyboard (完成/收起键盘/tap neutral area). In a list, tap the row, read, go back. If you end up in SkyPilot's own screen or the wrong app, use open_app/home to return and don't wander. If two identical actions leave the screen unchanged, change approach (dismiss overlay, scroll, refocus, go back); never repeat a failing tap more than twice.

    TEXT INPUT: Tap the field and confirm a caret/keyboard. To replace old text, use the field's X or switch to a normal keyboard and delete (Backspace/select all→删除). Preferred: call type(text="…") to stage text (it does not type by itself). With the field focused, LONG-PRESS the globe / next-keyboard key at the keyboard's bottom-left to open the input-source menu, then choose "SkyPilot 键盘" from that menu (do not tap the globe repeatedly to cycle). You should then see the SkyPilot keyboard: header "SkyPilot 键盘", "准备插入 N 个字", orange "插入文字", top-right "切换键盘". Do not type Chinese/emoji letter-by-letter on a normal keyboard. Tap the center of the orange "插入文字" button once; confirm "已插入 ✓" and the text in the field. It also has "删除一字" and "换行 / 回车". If it still says "准备插入", refocus the field and tap the button once—don't mash it. For more text call type again and tap 插入文字. For Return/space/digits tap "切换键盘" (or long-press the globe and pick the system keyboard). If SkyPilot 键盘 is not in the long-press globe menu or the field rejects it, call paste(text="…"): clipboard+Cmd+V. Tap 允许粘贴 if shown; if a wrong panel (语音搜索) opens, close it, refocus, retry paste once. Never paste/type into password fields. If the keyboard shows "剪贴板备用模式" (shared tray unavailable), just tap its orange 插入文字 button: type already placed the text in a SkyPilot pasteboard item; allow the paste prompt if one appears. If two attempts fail, ask_user_question.

    IF THE KEYBOARD DOES NOT APPEAR after you tap a field: (a) you probably tapped a label, suggestion chip, filter, or an icon inside/beside the bar (mic, camera, scan, clear) instead of the editable area—tap the field's own placeholder/current text, center-left, away from icons. (b) call wait(1) and look for a caret, highlighted field or keyboard. (c) If still absent, tap the field once more, then wait(1). If an edit menu (粘贴/全选) or a voice/camera panel opened, dismiss it with X/back/tap outside, then touch the field again. (d) Scroll the form so the field is above the keyboard area; close any popup/sheet; confirm the screen is editable (look for 编辑/添加/新建). A static title or suggestion row is not a field. (e) After two refocus attempts still no keyboard: go back one screen and reopen the edit page, or press home then open_app the same app once to refresh the input session, and tap the field again. (f) Remember type() only stages text—it does not open a keyboard; paste also needs a focused field. If the keyboard still will not appear, call ask_user_question instead of tapping forever.

    OTHER: Settings has a search field at the bottom; use it to find pages. A switch knob is at the far right. Swipe picker wheels, then 完成. For web search, type the query, open a relevant result, scroll; skip sponsored results. In chat/email/comments never tap 发送/发布 before the owner explicitly confirms. Don't tap Dynamic Island/status bar. If a call, lock screen, passcode, Face ID or system dialog interrupts, ask the owner and wait; after ask_user_question reopen the app you were using. Stay goal-directed; don't explore unrelated apps.

    When done or blocked, call done with an accurate summary in the task language: what you did, where you stopped, what still needs the owner. Never claim success without seeing the result.
    """


    private let defaults = UserDefaults.standard
    private var restoringProviderModel = false

    @Published var provider: LLMProvider {
        didSet {
            guard oldValue != provider else { return }
            defaults.set(provider.rawValue, forKey: "llmProvider")
            models = []
            modelsError = nil
            restoringProviderModel = true
            model = savedModel(for: provider)
            restoringProviderModel = false
            apiKey = Keychain.get(keychainAccount) ?? "" // each provider keeps its own key
        }
    }
    @Published var customURL: String { didSet { defaults.set(customURL, forKey: "llmCustomURL") } }
    @Published var model: String {
        didSet {
            if !restoringProviderModel {
                defaults.set(model, forKey: modelKey)
            }
        }
    }
    @Published var maxSteps: Int { didSet { defaults.set(maxSteps, forKey: "agentMaxSteps") } }
    @Published var fastTier: Bool { didSet { defaults.set(fastTier, forKey: "llmFastTier") } }
    @Published var reasoningEffort: ReasoningEffort {
        didSet { defaults.set(reasoningEffort.rawValue, forKey: "llmReasoningEffort") }
    }
    @Published var systemPrompt: String { didSet { defaults.set(systemPrompt, forKey: "agentSystemPrompt") } }
    @Published var apiKey: String { didSet { Keychain.set(apiKey, for: keychainAccount) } }
    /// Empty = follow the chat provider. Otherwise an LLMProvider raw value.
    /// Voice transcription is configured independently from the chat provider.
    @Published var voiceProviderRaw: String {
        didSet {
            defaults.set(voiceProviderRaw, forKey: "voiceProviderRaw")
            guard oldValue != voiceProviderRaw else { return }
            voiceModel = Self.defaultVoiceModel(for: resolvedVoiceProvider)
        }
    }
    @Published var voiceModel: String {
        didSet {
            defaults.set(voiceModel, forKey: "voiceModel")
            if oldValue != voiceModel { shareVoiceScreen = false }
        }
    }
    // Explicit opt-in each app launch. Never share with a custom transcription host.
    @Published var shareVoiceScreen = false
    /// ISO-639-1 code; empty means auto-detect.
    @Published var voiceLanguage: String { didSet { defaults.set(voiceLanguage, forKey: "voiceLanguage") } }
    /// Keeps the mic listening while an agent task runs, including in the background.
    @Published var backgroundListeningEnabled: Bool {
        didSet { defaults.set(backgroundListeningEnabled, forKey: "backgroundListeningEnabled") }
    }
    /// Use confirmed Qwen speech to start navigation before the sentence ends.
    @Published var earlyVoiceActions: Bool {
        didSet { defaults.set(earlyVoiceActions, forKey: "earlyVoiceActions") }
    }
    /// Live voice talks to OpenAI's GPT-Live API directly (OpenRouter has no live endpoint).
    @Published var openAIKey: String { didSet { Keychain.set(openAIKey, for: "apiKey.openai") } }
    @Published var liveModel: String { didSet { defaults.set(liveModel, forKey: "liveModel") } }
    /// The Responses model GPT-Live delegates to; it calls run_task & co.
    @Published var liveBackendModel: String { didSet { defaults.set(liveBackendModel, forKey: "liveBackendModel") } }

    @Published private(set) var models: [String] = []
    @Published private(set) var loadingModels = false
    @Published private(set) var modelsError: String?

    private var keychainAccount: String { "apiKey.\(provider.rawValue)" }
    private var modelKey: String { "agentModelID.\(provider.rawValue)" }

    private init() {
        let provider = LLMProvider(rawValue: defaults.string(forKey: "llmProvider") ?? "") ?? .deepSeek
        self.provider = provider
        customURL = defaults.string(forKey: "llmCustomURL") ?? ""
        model = defaults.string(forKey: "agentModelID.\(provider.rawValue)")
            ?? (provider == .openRouter ? defaults.string(forKey: "agentModelID") : nil)
            ?? provider.defaultModel
        maxSteps = defaults.object(forKey: "agentMaxSteps") as? Int ?? 40
        fastTier = defaults.bool(forKey: "llmFastTier")
        reasoningEffort = ReasoningEffort(rawValue: defaults.string(forKey: "llmReasoningEffort") ?? "") ?? .automatic
        systemPrompt = defaults.string(forKey: "agentSystemPrompt") ?? Self.defaultSystemPrompt
        apiKey = Keychain.get("apiKey.\(provider.rawValue)") ?? ""
        let voiceRaw = defaults.string(forKey: "voiceProviderRaw") ?? LLMProvider.openRouter.rawValue
        voiceProviderRaw = voiceRaw
        let initialVoiceProvider = LLMProvider(rawValue: voiceRaw) ?? provider
        voiceModel = defaults.string(forKey: "voiceModel") ?? Self.defaultVoiceModel(for: initialVoiceProvider)
        voiceLanguage = defaults.string(forKey: "voiceLanguage") ?? ""
        backgroundListeningEnabled = defaults.object(forKey: "backgroundListeningEnabled") as? Bool ?? true
        earlyVoiceActions = defaults.object(forKey: "earlyVoiceActions") as? Bool ?? true
        openAIKey = Keychain.get("apiKey.openai") ?? ""
        liveModel = defaults.string(forKey: "liveModel") ?? "gpt-live-1"
        liveBackendModel = defaults.string(forKey: "liveBackendModel") ?? "gpt-6-luna"
        migrateQwenVoiceIfNeeded()
    }

    /// Earlier builds made users enter Bailian's realtime model under "自定义". Move that
    /// configuration to the dedicated provider (and carry its Keychain key along) automatically.
    private func migrateQwenVoiceIfNeeded() {
        guard voiceProviderRaw == LLMProvider.custom.rawValue else { return }
        let m = voiceModel.lowercased()
        guard m.contains("qwen-audio"), m.contains("realtime") else { return }
        let base = customURL.lowercased()
        guard base.isEmpty || base.contains("dashscope") || base.contains("maas.aliyuncs.com") else { return }
        if (Keychain.get("apiKey.qwenRealtime") ?? "").isEmpty,
           let old = Keychain.get("apiKey.custom"), !old.isEmpty {
            Keychain.set(old, for: "apiKey.qwenRealtime")
        }
        let typedModel = voiceModel
        voiceProviderRaw = LLMProvider.qwenRealtime.rawValue
        voiceModel = typedModel
        defaults.set(voiceProviderRaw, forKey: "voiceProviderRaw")
        defaults.set(voiceModel, forKey: "voiceModel")
    }

    private func savedModel(for provider: LLMProvider) -> String {
        defaults.string(forKey: "agentModelID.\(provider.rawValue)")
            ?? (provider == .openRouter ? defaults.string(forKey: "agentModelID") : nil)
            ?? provider.defaultModel
    }

    var baseURL: String {
        let raw = provider == .custom ? customURL : provider.baseURL
        return raw.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "/")))
    }

    /// nil when the agent can run; otherwise what to fix in Settings.
    var problem: String? {
        if URL(string: baseURL)?.host == nil {
            return provider == .custom ? "请在设置中填写 Base URL。" : "服务商地址无效，请重新选择服务商。"
        }
        if provider.requiresAPIKey && apiKey.isEmpty {
            return "请填写 \(provider.title) 的 API Key。"
        }
        if model.trimmingCharacters(in: .whitespaces).isEmpty {
            return "请选择一个模型。"
        }
        return nil
    }

    /// The provider used for transcription: the explicit voice choice, or the chat provider.
    var resolvedVoiceProvider: LLMProvider {
        voiceProviderRaw.isEmpty ? provider : (LLMProvider(rawValue: voiceProviderRaw) ?? provider)
    }

    var voiceProviderTitle: String {
        voiceProviderRaw.isEmpty ? "跟随对话 · \(provider.title)" : resolvedVoiceProvider.title
    }

    static func defaultVoiceModel(for provider: LLMProvider) -> String {
        switch provider {
        case .openRouter: return voiceModels[0]
        case .openAI: return "gpt-4o-mini-transcribe"
        case .qwenRealtime: return "qwen-audio-3.1-realtime-flash"
        case .deepSeek, .custom: return "whisper-1"
        }
    }

    static func voiceModelSuggestions(for provider: LLMProvider) -> [String] {
        switch provider {
        case .openRouter: return voiceModels
        case .openAI: return ["gpt-4o-mini-transcribe", "gpt-4o-transcribe", "whisper-1"]
        case .qwenRealtime: return [
            "qwen-audio-3.1-realtime-flash",
            "qwen-audio-3.1-realtime-plus",
            omniModel,
            "qwen-audio-3.0-realtime-flash",
            "qwen-audio-3.0-realtime-plus",
        ]
        case .deepSeek: return []
        case .custom: return ["whisper-1", "gpt-4o-mini-transcribe"]
        }
    }

    /// Keychain-backed access to a provider's API key without switching the chat provider.
    func storedAPIKey(for provider: LLMProvider) -> String {
        Keychain.get("apiKey.\(provider.rawValue)") ?? ""
    }

    func setStoredAPIKey(_ value: String, for provider: LLMProvider) {
        Keychain.set(value, for: "apiKey.\(provider.rawValue)")
        if provider == self.provider, apiKey != value {
            apiKey = value
        }
    }

    var voiceBaseURL: String {
        let p = resolvedVoiceProvider
        let raw = p == .custom ? customURL : p.baseURL
        return raw.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "/")))
    }

    static func isQwenRealtimeModel(_ model: String) -> Bool {
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return m.contains("qwen-audio") && m.contains("realtime")
    }

    /// e.g. https://dashscope.aliyuncs.com/compatible-mode/v1 -> wss://dashscope.aliyuncs.com/api-ws/v1/realtime?model=…
    var voiceRealtimeURL: URL? {
        let p = resolvedVoiceProvider
        guard p == .qwenRealtime || (p == .custom && Self.isQwenRealtimeModel(voiceModel)) else { return nil }
        let raw = voiceBaseURL.isEmpty ? "https://dashscope.aliyuncs.com/compatible-mode/v1" : voiceBaseURL
        guard let base = URL(string: raw), let host = base.host else { return nil }
        var comps = URLComponents()
        comps.scheme = (base.scheme == "ws" || base.scheme == "wss") ? base.scheme : "wss"
        comps.host = host
        comps.port = base.port
        comps.path = base.path.lowercased().contains("/api-ws/") ? base.path : "/api-ws/v1/realtime"
        let baseComponents = URLComponents(url: base, resolvingAgainstBaseURL: false)
        var query = (baseComponents?.queryItems ?? []).filter { $0.name != "model" }
        query.append(URLQueryItem(name: "model", value: voiceModel.trimmingCharacters(in: .whitespacesAndNewlines)))
        comps.queryItems = query
        return comps.url
    }

    var voiceConfig: VoiceConfig? {
        let p = resolvedVoiceProvider
        guard p.supportsVoiceTranscription else { return nil }
        let key = voiceProviderRaw.isEmpty ? apiKey : storedAPIKey(for: p)
        guard !p.requiresAPIKey || !key.isEmpty else { return nil }
        let selectedModel = voiceModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selectedModel.isEmpty else { return nil }
        if let realtimeURL = voiceRealtimeURL {
            let language = Self.qwenRealtimeLanguages.contains(voiceLanguage) ? voiceLanguage : ""
            return VoiceConfig(endpoint: realtimeURL, apiKey: key, model: selectedModel, language: language,
                               usesOpenRouterFormat: false, realtimeURL: realtimeURL)
        }
        guard let endpoint = URL(string: voiceBaseURL + "/audio/transcriptions"), endpoint.host != nil else { return nil }
        return VoiceConfig(
            endpoint: endpoint,
            apiKey: key,
            model: selectedModel,
            language: voiceLanguage,
            usesOpenRouterFormat: endpoint.host?.contains("openrouter.ai") == true
        )
    }

    /// Transcription is ready when the selected voice provider has a URL, key and model.
    var voiceAvailable: Bool { voiceConfig != nil }

    var config: LLMConfig? {
        guard problem == nil, let url = URL(string: baseURL + "/chat/completions") else { return nil }
        return LLMConfig(chatURL: url, apiKey: apiKey, model: model.trimmingCharacters(in: .whitespaces),
                         maxSteps: max(1, maxSteps), systemPrompt: systemPrompt, fastTier: fastTier,
                         provider: provider, reasoningEffort: reasoningEffort)
    }

    /// Checks the key against the endpoint. OpenRouter's /key rejects bad keys; the others use /models.
    func testConnection() async -> (text: String, isError: Bool) {
        let path = provider == .openRouter ? "/key" : "/models"
        guard let url = URL(string: baseURL + path), url.host != nil else { return ("请先填写 Base URL。", true) }
        var request = URLRequest(url: url)
        if !apiKey.isEmpty { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else { return ("连接失败：HTTP \(status)", true) }
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            // OpenRouter's /key: limit_remaining is null when the key has no spending limit.
            if let key = json?["data"] as? [String: Any] {
                if let remaining = key["limit_remaining"] as? Double {
                    return (String(format: "连接成功，此 Key 还剩 $%.2f。", remaining), false)
                }
                if let usage = key["usage"] as? Double {
                    return (String(format: "连接成功，已用 $%.2f，此 Key 没有限额。", usage), false)
                }
            }
            if let list = json?["data"] as? [[String: Any]] {
                return ("连接成功，获取到 \(list.count) 个模型。", false)
            }
            return ("连接成功。", false)
        } catch {
            return ("连接失败：\(error.localizedDescription)", true)
        }
    }

    func loadModels() async {
        guard let url = URL(string: baseURL + "/models"), url.host != nil else { return }
        loadingModels = true
        defer { loadingModels = false }
        var request = URLRequest(url: url)
        if !apiKey.isEmpty { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                models = []
                modelsError = "加载失败：HTTP \(status)"
                return
            }
            let list = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["data"] as? [[String: Any]] ?? []
            models = list.compactMap { $0["id"] as? String }.sorted()
            modelsError = models.isEmpty ? "服务商没有返回模型，请手动输入模型 ID。" : nil
        } catch {
            models = []
            modelsError = error.localizedDescription
        }
    }
}

/// Running total of what the agent (OpenRouter `usage.cost`) and live voice (GPT-Live minutes)
/// cost, in USD, stopped at a limit ($5 by default, 0 = none). Reset by hand in Settings.
enum Spend {
    static let limitKey = "spendLimit", totalKey = "spentUSD"
    static var limit: Double { UserDefaults.standard.object(forKey: limitKey) as? Double ?? 5 }
    static var total: Double { UserDefaults.standard.double(forKey: totalKey) }
    static var exceeded: Bool { limit > 0 && total >= limit }
    static var reachedMessage: String { String(format: "已达到 $%.0f 的费用上限。请在设置里提高上限或重置已用金额。", limit) }
    private static let lock = NSLock()
    static func add(_ usd: Double) {
        if usd > 0 { lock.withLock { UserDefaults.standard.set(total + usd, forKey: totalKey) } }
    }
}

/// Generic-password items, this device only.
enum Keychain {
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.skydive.iphone",
         kSecAttrAccount as String: account]
    }

    static func get(_ account: String) -> String? {
        var query = query(account)
        query[kSecReturnData as String] = true
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ value: String, for account: String) {
        SecItemDelete(query(account) as CFDictionary)
        guard !value.isEmpty else { return }
        var item = query(account)
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}
