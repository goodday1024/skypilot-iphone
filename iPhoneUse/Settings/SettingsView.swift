//
//  SettingsView.swift
//  iPhoneUse
//
//  A setup checklist first (what the agent needs to run), then agent options.
//  Each checklist row opens the screen that fixes it.
//

import CoreLocation
import SwiftUI

private enum Links {
    static let repo = URL(string: "https://github.com/EliotAndres/iphone-use-app")!
    static let pairingFileGuide = URL(string: "https://github.com/StikDebug/StikDebug-Guide/blob/main/pairing_file.md")!
    static let openRouterKeys = URL(string: "https://openrouter.ai/settings/keys")!
}

enum CheckState { case done, warning, error, working }

struct CheckRow: View {
    let title: String
    let detail: String
    let state: CheckState

    init(_ title: String, detail: String, state: CheckState) {
        self.title = title
        self.detail = detail
        self.state = state
    }

    var body: some View {
        HStack(spacing: 12) {
            Group {
                switch state {
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .warning: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                case .error: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                case .working: ProgressView()
                }
            }
            .font(.title3)
            .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(.primary)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

private extension Connection.Step {
    var summary: String {
        switch self {
        case .idle: "尚未连接"
        case .working(let message): sdLocalizedConnectionMessage(message)
        case .ready: VPNMode.current == .localDevVPN ? "已通过 LocalDevVPN 连接" : "已连接此 iPhone"
        case .failed(let message): message
        }
    }

    var checkState: CheckState {
        switch self {
        case .idle: .warning
        case .working: .working
        case .ready: .done
        case .failed: .error
        }
    }
}

struct LLMSettingsView: View {
    @ObservedObject var settings: LLMSettings
    @State private var isTesting = false
    @State private var testMessage: (text: String, isError: Bool)?

    var body: some View {
        Form {
            Section {
                Picker("模型服务", selection: $settings.provider) {
                    ForEach(LLMProvider.chatProviders) { Text($0.title).tag($0) }
                }
                if settings.provider == .custom {
                    TextField("Base URL", text: $settings.customURL, prompt: Text(verbatim: "https://…/v1"))
                        .keyboardType(.URL)
                }
                SecureField("API Key", text: $settings.apiKey,
                            prompt: Text(settings.provider == .custom ? "API Key（可选）" : "API Key"))
                ModelPicker(settings: settings)
                if !settings.provider.quickModels.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(settings.provider.quickModels, id: \.self) { model in
                                Button(settings.model == model ? "✓ \(quickName(model))" : quickName(model)) {
                                    settings.model = model
                                }
                                .buttonStyle(.haptic(.bordered))
                                .lineLimit(1)
                                .disabled(settings.model == model)
                            }
                        }
                    }
                }
                Picker("思考强度", selection: $settings.reasoningEffort) {
                    ForEach(ReasoningEffort.allCases) { effort in
                        Text(effort.title).tag(effort)
                    }
                }
                if settings.provider == .openRouter {
                    Toggle("可用时使用极速档（费用更高）", isOn: $settings.fastTier)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("思考强度会随每次模型请求发送；自动=沿用该模型的默认值。不同服务商支持的档位不同，不支持时会退回默认。")
                        .font(.footnote)
                    if let keyURL = settings.provider.keyURL {
                        Link(settings.provider == .openRouter ? "获取 OpenRouter API Key"
                             : settings.provider == .openAI ? "获取 OpenAI API Key" : "获取 DeepSeek API Key",
                             destination: keyURL)
                    }
                    Text(settings.provider.hint)
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()

            Section {
                Button("测试连接") {
                    isTesting = true
                    testMessage = nil
                    Task {
                        testMessage = await settings.testConnection()
                        isTesting = false
                    }
                }
                .disabled(isTesting)
                if isTesting {
                    ProgressView()
                } else if let testMessage {
                    Text(testMessage.text)
                        .font(.caption)
                        .foregroundStyle(testMessage.isError ? .red : .green)
                }
            }
        }
        .navigationTitle("模型 API Key")
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: settings.provider) { _, _ in
            testMessage = nil
            isTesting = false
        }
    }

    private func quickName(_ model: String) -> String {
        if model.contains("haiku") { return "Haiku" }
        if model.contains("sonnet") { return "Sonnet" }
        if model == "deepseek-flash" { return "DeepSeek Flash" }
        if model == "deepseek-v4-pro" { return "DeepSeek V4 Pro" }
        if model.contains("/"), let tail = model.split(separator: "/").last { return String(tail) }
        return model
    }
}

struct ConnectionSettingsView: View {
    @ObservedObject var connection: Connection
    @AppStorage(VPNMode.key) private var vpnMode = VPNMode.builtIn
    @State private var showDDIConfirmation = false
    @State private var isRedownloadingDDI = false
    @State private var ddiProgress = 0.0
    @State private var ddiMessage: (text: String, isError: Bool)?

    var body: some View {
        Form {
            Section {
                CheckRow("状态", detail: connection.step.summary, state: connection.step.checkState)
                Picker("VPN 方式", selection: $vpnMode) {
                    Text("内置").tag(VPNMode.builtIn)
                    Text("LocalDevVPN").tag(VPNMode.localDevVPN)
                }
                Button("重新连接") { Task { await connection.connect(force: true) } }
                    .disabled(connection.step.checkState == .working || !connection.hasPairingFile)
            } footer: {
                if vpnMode == .builtIn {
                    Text("启动内置的本机回环 VPN，连接到此 iPhone 的开发者服务，并挂载开发者磁盘映像。")
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("用于没有 Network Extension 权限的构建（免费 Apple ID）。先打开 LocalDevVPN，再点“重新连接”。")
                        Link("获取 LocalDevVPN", destination: VPNMode.localDevVPNURL)
                    }
                }
            }
            Section {
                Button("重新下载开发者磁盘映像") { showDDIConfirmation = true }
                    .disabled(isRedownloadingDDI)
                if isRedownloadingDDI {
                    ProgressView(value: ddiProgress)
                } else if let ddiMessage {
                    Text(ddiMessage.text)
                        .font(.caption)
                        .foregroundStyle(ddiMessage.isError ? .red : .secondary)
                }
            } footer: {
                Text("仅在反复挂载失败时使用，例如 iOS 升级之后。")
            }
        }
        .navigationTitle("此 iPhone 的连接")
        .confirmationDialog("重新下载开发者磁盘映像？", isPresented: $showDDIConfirmation, titleVisibility: .visible) {
            Button("重新下载", role: .destructive) { redownloadDDI() }
        }
    }

    private func redownloadDDI() {
        isRedownloadingDDI = true
        ddiMessage = nil
        Task {
            do {
                try await DeveloperDiskImageService.shared.redownload { progress, _ in
                    Task { @MainActor in ddiProgress = progress }
                }
                ddiMessage = ("开发者磁盘映像已下载。", false)
            } catch {
                ddiMessage = ("下载失败：\(error.localizedDescription)", true)
            }
            isRedownloadingDDI = false
        }
    }
}

struct BackgroundSettingsView: View {
    @ObservedObject var location: BackgroundLocationManager
    @AppStorage("keepAliveAudio") private var keepAliveAudio = true
    @AppStorage("keepAliveLocation") private var keepAliveLocation = true

    var body: some View {
        Form {
            Section {
                LabeledContent("定位权限", value: authorizationText)
                if location.authorization == .notDetermined {
                    Button("允许访问定位") { location.requestAuthorizationIfNeeded() }
                } else if location.authorization != .authorizedAlways {
                    Button("打开系统设置") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
            } footer: {
                Text("只有在定位权限为“始终”时，后台定位才能帮助代理保持运行。")
            }
            Section {
                Toggle("静音音频", isOn: $keepAliveAudio)
                    .onChange(of: keepAliveAudio) { _, enabled in
                        if !enabled, !keepAliveLocation { keepAliveLocation = true }
                        keepAliveDidChange()
                    }
                Toggle("后台定位", isOn: $keepAliveLocation)
                    .onChange(of: keepAliveLocation) { _, enabled in
                        if enabled {
                            location.requestAuthorizationIfNeeded()
                        } else if !keepAliveAudio {
                            keepAliveAudio = true
                        }
                        keepAliveDidChange()
                    }
            } footer: {
                Text("让代理在操作其他 App 时继续运行。两项至少保留一项。")
            }
        }
        .navigationTitle("在后台继续运行")
    }

    private var authorizationText: String {
        switch location.authorization {
        case .authorizedAlways: "始终"
        case .authorizedWhenInUse: "使用 App 时"
        case .notDetermined: "尚未询问"
        default: "已拒绝"
        }
    }

    private func keepAliveDidChange() {
        BackgroundAudioManager.shared.configurationDidChange()
        BackgroundLocationManager.shared.configurationDidChange()
    }
}

struct SystemPromptEditor: View {
    @ObservedObject var settings: LLMSettings

    var body: some View {
        TextEditor(text: $settings.systemPrompt)
            .font(.callout)
            .padding(.horizontal)
            .navigationTitle("自定义指令")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("恢复默认") { settings.systemPrompt = LLMSettings.defaultSystemPrompt }
                    .disabled(settings.systemPrompt == LLMSettings.defaultSystemPrompt)
            }
    }
}

struct CreditsView: View {
    private let credits: [(name: String, detail: String, url: String)] = [
        ("iphone-use-app", "基础的 iPhone 自主操控架构、设备会话、代理循环与界面思路，本项目的直接上游（AGPL-3.0）。",
         "https://github.com/EliotAndres/iphone-use-app"),
        ("OpenAI Skydive", "界面与产品概念灵感。本项目是非官方作品，与 OpenAI 无关联。",
         "https://openai.com/index/meet-skydive/"),
        ("StikDebug", "回环隧道、配对文件与开发者磁盘映像代码基于 StikDebug。",
         "https://github.com/StephenDev0/StikDebug"),
        ("idevice", "与 iPhone 开发者服务通信的 Rust 库。",
         "https://github.com/jkcoxson/idevice"),
        ("LocalDevVPN / StosVPN", "回环 VPN 基于 SideStore 团队的 StosVPN，经由 LocalDevVPN。",
         "https://github.com/jkcoxson/LocalDevVPN"),
        ("esp32-iphone-agent", "模型服务与模型选择器的设计参考。",
         "https://github.com/onehumanbeing/esp32-iphone-agent"),
        ("DeveloperDiskImage", "首次运行时下载的开发者磁盘映像。",
         "https://github.com/doronz88/DeveloperDiskImage"),
    ]

    var body: some View {
        List(credits, id: \.name) { credit in
            Link(destination: URL(string: credit.url)!) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(credit.name).foregroundStyle(.primary)
                    Text(credit.detail).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("致谢与许可")
    }
}
