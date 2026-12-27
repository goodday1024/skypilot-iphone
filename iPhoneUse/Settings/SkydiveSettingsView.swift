import CoreLocation
import SwiftUI
import UIKit

private enum SettingsLinks {
    static let repo = URL(string: "https://github.com/EliotAndres/iphone-use-app")!
    static let pairingGuide = URL(string: "https://github.com/StikDebug/StikDebug-Guide/blob/main/pairing_file.md")!
}

private enum SettingsTone {
    case ok, warn, working, none
}

struct SettingsCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .background(Color.sdCard, in: RoundedRectangle(cornerRadius: 19, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 19, style: .continuous)
                .stroke(Color.sdBorder, lineWidth: 0.85)
        }
    }
}

private struct SettingsRowDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.sdHairline)
            .frame(height: 0.7)
            .padding(.leading, 52)
    }
}

private struct SettingsRow: View {
    let symbol: String
    let title: String
    let detail: String
    var tone: SettingsTone = .none
    var showsChevron = true

    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.sdSecondary)
                .frame(width: 31, height: 31)
                .background(Color.sdSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(Color.sdHairline, lineWidth: 0.7)
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.sdText)
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.sdSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: 6)

            switch tone {
            case .ok:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(Color.sdGreen)
            case .warn:
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(Color.sdOrange)
            case .working:
                ProgressView().controlSize(.mini)
            case .none:
                EmptyView()
            }

            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Color.sdTertiary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }
}

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var llm = LLMSettings.shared
    @ObservedObject private var connection = Connection.shared
    @ObservedObject private var location = BackgroundLocationManager.shared
    @ObservedObject private var agent = PhoneAgent.shared

    @AppStorage("keepAliveLocation") private var keepAliveLocation = true
    @AppStorage(Spend.limitKey) private var spendLimit = 5.0
    @AppStorage(Spend.totalKey) private var spent = 0.0
    @AppStorage("appAppearance") private var appearance = "system"

    @State private var hasPairingFile = Connection.shared.hasPairingFile
    @State private var isShowingPairingFilePicker = false
    @State private var pairingMessage: (text: String, isError: Bool)?
    @State private var showClearHistoryConfirmation = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    intro
                    setupSection
                    voiceAndAgentSection
                    appearanceSection
                    aboutSection
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 28)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(Color.sdBackground.ignoresSafeArea())
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.sdText)
                }
            }
            .toolbarBackground(Color.sdBackground, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
        }
        .task { await connection.connect() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { hasPairingFile = connection.hasPairingFile }
        }
        .onChange(of: isShowingPairingFilePicker) { _, showing in
            if !showing { hasPairingFile = connection.hasPairingFile }
        }
        .fileImporter(
            isPresented: $isShowingPairingFilePicker,
            allowedContentTypes: PairingFileStore.supportedContentTypes
        ) { result in
            do {
                try PairingFileStore.importFromPicker(result.get())
                hasPairingFile = true
                pairingMessage = ("已导入，正在连接…", false)
                Task { await connection.connect(force: true) }
            } catch {
                pairingMessage = ("导入失败：\(error.localizedDescription)", true)
            }
        }
        .confirmationDialog("删除全部会话？", isPresented: $showClearHistoryConfirmation, titleVisibility: .visible) {
            Button("清除历史记录", role: .destructive) { agent.clearHistory() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("所有旧任务、操作记录和步骤截图都会被删除，无法恢复。")
        }
    }

    private var intro: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text("把 \(sdDeviceName) 交给 SkyPilot")
                    .font(.system(size: 22, weight: .bold))
                    .tracking(-0.5)
                    .foregroundStyle(Color.sdText)
                Text("设置一次。之后每个任务都由这台 \(sdDeviceName) 自己运行，不需要 Mac 或额外的硬件。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.sdSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            SkydiveMark(size: 46)
                .padding(.top, 2)
        }
        .padding(.horizontal, 2)
    }

    // MARK: Setup

    private var isPhoneReady: Bool {
        if case .ready = connection.step { return true }
        return false
    }

    private var setupRemaining: Int {
        [llm.problem != nil, !isPhoneReady].filter { $0 }.count
    }

    private var setupSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("开始前")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.sdSecondary)
                Spacer()
                Text(setupRemaining == 0 ? "已就绪" : "\(setupRemaining) 项待完成")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(setupRemaining == 0 ? Color.sdGreen : Color.sdSecondary)
            }
            .padding(.horizontal, 4)

            SettingsCard {
                NavigationLink {
                    LLMSettingsView(settings: llm)
                } label: {
                    SettingsRow(
                        symbol: "cpu",
                        title: "模型 API Key",
                        detail: llm.problem ?? "\(llm.provider.title) · \(llm.model)",
                        tone: llm.problem == nil ? .ok : .warn
                    )
                }
                .buttonStyle(.plain)

                SettingsRowDivider()

                NavigationLink {
                    OnDevicePairingView(onPaired: {
                        hasPairingFile = true
                        pairingMessage = ("已通过系统设置完成配对，pairingFile.plist 已保存。", false)
                    })
                } label: {
                    SettingsRow(
                        symbol: "dot.radiowaves.left.and.right",
                        title: "本机配对（iOS 27）",
                        detail: "无需 Mac · 在 设置 → 隐私与安全性 → 开发者模式 里选 SkyPilot",
                        tone: .none
                    )
                }
                .buttonStyle(.plain)

                SettingsRowDivider()

                Button {
                    isShowingPairingFilePicker = true
                } label: {
                    SettingsRow(
                        symbol: "doc.badge.plus",
                        title: "配对文件",
                        detail: hasPairingFile ? "已导入 · 点按可替换" : "点按导入 pairingFile.plist",
                        tone: hasPairingFile ? .ok : .warn,
                        showsChevron: false
                    )
                }
                .buttonStyle(.plain)

                SettingsRowDivider()

                NavigationLink {
                    ConnectionSettingsView(connection: connection)
                } label: {
                    SettingsRow(
                        symbol: "iphone.gen3",
                        title: "此 \(sdDeviceName) 的连接",
                        detail: connection.step.settingsDetail,
                        tone: connection.step.settingsTone
                    )
                }
                .buttonStyle(.plain)

                SettingsRowDivider()

                NavigationLink {
                    BackgroundSettingsView(location: location)
                } label: {
                    SettingsRow(
                        symbol: "moon.zzz",
                        title: "在后台继续运行",
                        detail: backgroundDetail,
                        tone: backgroundTone
                    )
                }
                .buttonStyle(.plain)
            }

            if let pairingMessage {
                Text(pairingMessage.text)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(pairingMessage.isError ? Color.sdRed : Color.sdSecondary)
                    .padding(.horizontal, 4)
            }

            Link(destination: SettingsLinks.pairingGuide) {
                HStack(spacing: 5) {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 11, weight: .semibold))
                    Text("配对说明（iOS 27+ 可直接配对；更早版本需导入 pairing 文件）")
                        .font(.system(size: 11.5, weight: .medium))
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 8.5, weight: .bold))
                }
                .foregroundStyle(Color.sdSecondary)
                .padding(.horizontal, 4)
                .padding(.top, 1)
            }
        }
    }

    private var backgroundTone: SettingsTone {
        if !keepAliveLocation && location.authorization != .denied { return .ok }
        return location.authorization == .authorizedAlways ? .ok : .none
    }

    private var backgroundDetail: String {
        if !keepAliveLocation && location.authorization != .denied { return "静音音频" }
        switch location.authorization {
        case .authorizedAlways: return "静音音频 + 后台定位"
        case .notDetermined: return "允许定位，可提高稳定性"
        case .authorizedWhenInUse: return "定位权限需改为“始终”"
        default: return "仅静音音频"
        }
    }

    // MARK: Voice and agent

    private var voiceDetail: String {
        if llm.voiceAvailable {
            return "\(llm.voiceProviderTitle) · \(llm.voiceModel) · \(llm.voiceLanguage.isEmpty ? "自动识别语言" : llm.voiceLanguage)"
        }
        if !llm.resolvedVoiceProvider.supportsVoiceTranscription {
            return "\(llm.resolvedVoiceProvider.title) 不支持语音转写，点按配置其他服务商"
        }
        return "未配置完成 · 点按选择服务商、填写 Key 和模型"
    }

    private var voiceAndAgentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("语音与代理")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.sdSecondary)
                .padding(.horizontal, 4)

            SettingsCard {
                NavigationLink {
                    VoiceSettingsView(settings: llm)
                } label: {
                    SettingsRow(
                        symbol: "waveform",
                        title: "语音输入",
                        detail: voiceDetail,
                        tone: llm.voiceAvailable ? .ok : .none
                    )
                }
                .buttonStyle(.plain)

                SettingsRowDivider()

                HStack(spacing: 11) {
                    Image(systemName: "list.number")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.sdSecondary)
                        .frame(width: 31, height: 31)
                        .background(Color.sdSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("最大步骤数")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.sdText)
                        Text("每个任务最多让模型操作多少次")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.sdSecondary)
                    }
                    Spacer(minLength: 4)
                    Stepper("", value: $llm.maxSteps, in: 5...200, step: 5)
                        .labelsHidden()
                    Text("\(llm.maxSteps)")
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Color.sdText)
                        .frame(minWidth: 28, alignment: .trailing)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)

                SettingsRowDivider()

                HStack(spacing: 11) {
                    Image(systemName: "dollarsign.circle")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.sdSecondary)
                        .frame(width: 31, height: 31)
                        .background(Color.sdSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("费用上限")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.sdText)
                        Text(String(format: "已用 $%.2f · 0 表示不限制", spent))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.sdSecondary)
                    }
                    Spacer(minLength: 4)
                    Stepper("", value: $spendLimit, in: 0...200, step: 1)
                        .labelsHidden()
                    Text(spendLimit == 0 ? "不限" : String(format: "$%.0f", spendLimit))
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Color.sdText)
                        .frame(minWidth: 32, alignment: .trailing)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)

                SettingsRowDivider()

                NavigationLink {
                    SystemPromptEditor(settings: llm)
                } label: {
                    SettingsRow(
                        symbol: "text.alignleft",
                        title: "自定义指令",
                        detail: llm.systemPrompt == LLMSettings.defaultSystemPrompt ? "使用默认指令" : "已自定义"
                    )
                }
                .buttonStyle(.plain)

                SettingsRowDivider()

                NavigationLink {
                    ShortcutsGuideView()
                } label: {
                    SettingsRow(
                        symbol: "link",
                        title: "快捷指令与 Deep Link",
                        detail: "从 Siri、快捷指令或 skydive:// 开始任务"
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: Appearance and about

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("外观")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.sdSecondary)
                .padding(.horizontal, 4)

            SettingsCard {
                HStack(spacing: 8) {
                    AppearanceChoice(title: "跟随系统", symbol: "circle.lefthalf.filled", value: "system", selection: $appearance)
                    AppearanceChoice(title: "浅色", symbol: "sun.max", value: "light", selection: $appearance)
                    AppearanceChoice(title: "深色", symbol: "moon", value: "dark", selection: $appearance)
                }
                .padding(10)
            }
        }
    }

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("数据与关于")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.sdSecondary)
                .padding(.horizontal, 4)

            SettingsCard {
                Button {
                    showClearHistoryConfirmation = true
                } label: {
                    SettingsRow(
                        symbol: "trash",
                        title: "清除历史记录",
                        detail: agent.isRunning ? "任务进行中，暂时无法清除" : "删除所有旧任务与步骤截图",
                        tone: .none,
                        showsChevron: false
                    )
                }
                .buttonStyle(.plain)
                .disabled(agent.isRunning)

                SettingsRowDivider()

                NavigationLink {
                    CreditsView()
                } label: {
                    SettingsRow(
                        symbol: "heart.text.square",
                        title: "致谢与许可",
                        detail: "StikDebug · idevice · LocalDevVPN 等"
                    )
                }
                .buttonStyle(.plain)

                SettingsRowDivider()

                Link(destination: SettingsLinks.repo) {
                    SettingsRow(
                        symbol: "chevron.left.forwardslash.chevron.right",
                        title: "基础项目",
                        detail: "iphone-use-app · AGPL-3.0",
                        showsChevron: false
                    )
                }
                .buttonStyle(.plain)

                SettingsRowDivider()

                HStack(spacing: 11) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.sdSecondary)
                        .frame(width: 31, height: 31)
                        .background(Color.sdSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    Text("版本")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.sdText)
                    Spacer()
                    Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
                        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color.sdSecondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
            }

            Text("SkyPilot 是致敬 OpenAI Skydive 的非官方概念作品。全部分析与操作都在这台 \(sdDeviceName) 上完成；截图和任务历史只保存在本机。")
                .font(.system(size: 11.5))
                .foregroundStyle(Color.sdTertiary)
                .lineSpacing(2)
                .padding(.horizontal, 4)
                .padding(.top, 2)
        }
    }
}

private struct AppearanceChoice: View {
    let title: String
    let symbol: String
    let value: String
    @Binding var selection: String

    private var selected: Bool { selection == value }

    var body: some View {
        Button {
            withAnimation(.easeOut(duration: 0.18)) { selection = value }
        } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(selected ? Color.sdText : Color.sdSecondary)
            .frame(maxWidth: .infinity)
            .frame(height: 56)
            .background(selected ? Color.sdSurfaceStrong : Color.clear, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .stroke(Color.sdBorder, lineWidth: 0.8)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private extension Connection.Step {
    var settingsDetail: String {
        switch self {
        case .idle: return "尚未连接"
        case .working(let message): return sdLocalizedConnectionMessage(message)
        case .ready: return "已连接，可以开始"
        case .failed(let message):
            if message.contains("pairing file") || message.contains("配对文件") { return "配对文件无效或尚未导入" }
            if message.contains("Connect") || message.contains("connect") { return "尚未连接 · 点按查看详情" }
            return message
        }
    }

    var settingsTone: SettingsTone {
        switch self {
        case .idle: return .warn
        case .working: return .working
        case .ready: return .ok
        case .failed: return .warn
        }
    }
}

// MARK: - Voice

struct VoiceSettingsView: View {
    @ObservedObject var settings: LLMSettings
    @ObservedObject private var listener = BackgroundVoiceListener.shared
    @ObservedObject private var agent = PhoneAgent.shared

    private var resolved: LLMProvider { settings.resolvedVoiceProvider }

    private var providerOptions: [LLMProvider] {
        [.qwenRealtime, .openRouter, .openAI, .custom]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SettingsCard {
                    HStack(spacing: 11) {
                        Image(systemName: "waveform")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color.sdSecondary)
                            .frame(width: 31, height: 31)
                            .background(Color.sdSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        Text("转写服务商")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.sdText)
                        Spacer(minLength: 6)
                        Picker("转写服务商", selection: $settings.voiceProviderRaw) {
                            Text("跟随对话").tag("")
                            ForEach(providerOptions) { provider in
                                Text(shortTitle(provider)).tag(provider.rawValue)
                            }
                        }
                        .labelsHidden()
                        .tint(Color.sdSecondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)

                    if resolved == .custom {
                        SettingsRowDivider()
                        TextField("Base URL", text: $settings.customURL, prompt: Text(verbatim: "https://…/v1"))
                            .font(.system(size: 13.5))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 12)
                    }
                    if resolved == .qwenRealtime {
                        SettingsRowDivider()
                        VStack(alignment: .leading, spacing: 5) {
                            Text("实时 WebSocket 端点")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Color.sdText)
                            Text(settings.voiceRealtimeURL?.absoluteString ?? "—")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Color.sdSecondary)
                                .textSelection(.enabled)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                    }

                    SettingsRowDivider()

                    if settings.voiceProviderRaw.isEmpty {
                        SettingsRow(
                            symbol: "key",
                            title: "API Key",
                            detail: settings.apiKey.isEmpty ? "当前对话服务商尚未填写 Key" : "使用当前对话服务商的 Key",
                            tone: settings.apiKey.isEmpty ? .warn : .ok,
                            showsChevron: false
                        )
                    } else {
                        HStack(spacing: 11) {
                            Image(systemName: "key")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Color.sdSecondary)
                                .frame(width: 31, height: 31)
                                .background(Color.sdSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            SecureField(resolved.requiresAPIKey ? "\(shortTitle(resolved)) API Key" : "API Key（可选）",
                                        text: binding(forKeyOf: resolved))
                                .font(.system(size: 13.5))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                    }
                }

                SettingsCard {
                    Toggle(isOn: $settings.backgroundListeningEnabled) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("持续语音监听")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Color.sdText)
                            Text("普通任务结束后关闭麦克风。待命时持续监听，说「结束待命」即可退出。")
                                .font(.system(size: 12))
                                .foregroundStyle(Color.sdSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .tint(Color.sdAccent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)

                    if settings.voiceRealtimeURL != nil {
                        SettingsRowDivider()
                        Toggle(isOn: $settings.earlyVoiceActions) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("边说边做")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(Color.sdText)
                                Text("听清应用名后可直接打开或回主屏幕。说话时准备实时画面，部分指令会提前把文字和画面发给对话模型，可能产生额外费用。点按和输入等你说完。")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Color.sdSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .tint(Color.sdAccent)
                        .disabled(!settings.backgroundListeningEnabled)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        if resolved == .qwenRealtime && settings.voiceModel == LLMSettings.omniModel {
                            SettingsRowDivider()
                            Toggle(isOn: $settings.shareVoiceScreen) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Omni 同步看屏").font(.system(size: 14, weight: .semibold))
                                    Text("待命时检测到说话，会把当前屏幕和语音一起发给百炼，最多每秒一帧，画面可能包含隐私。用于定位搜索等导航控件。与对话模型并行，可能增加用量。重启后关闭。")
                                        .font(.system(size: 12)).foregroundStyle(Color.sdSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .tint(Color.sdAccent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .disabled(!settings.earlyVoiceActions || !settings.backgroundListeningEnabled)
                        }
                    }

                    SettingsRowDivider()

                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: "waveform.badge.mic")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(listener.isListening ? Color.sdAccent : Color.sdSecondary)
                            .frame(width: 18)
                        Text(listenerStatusText)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.sdSecondary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)

                    if let timing = agent.voiceTiming {
                        SettingsRowDivider()
                        Text("上次语音 · " + timing)
                            .lineSpacing(3)
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(Color.sdSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                    }
                }

                SettingsCard {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text("转写模型")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(Color.sdText)
                            Spacer()
                            let suggestions = LLMSettings.voiceModelSuggestions(for: resolved)
                            if !suggestions.isEmpty {
                                Menu {
                                    ForEach(suggestions, id: \.self) { model in
                                        Button(model) { settings.voiceModel = model }
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Text("推荐模型")
                                        Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold))
                                    }
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Color.sdSecondary)
                                }
                            }
                        }
                        TextField("模型 ID", text: $settings.voiceModel)
                            .font(.system(size: 14, weight: .medium, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 11)

                    SettingsRowDivider()

                    HStack(spacing: 11) {
                        Image(systemName: "globe")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color.sdSecondary)
                            .frame(width: 31, height: 31)
                            .background(Color.sdSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        Text("识别语言")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.sdText)
                        Spacer(minLength: 6)
                        Picker("识别语言", selection: $settings.voiceLanguage) {
                            Text("自动识别").tag("")
                            ForEach(LLMSettings.voiceLanguages, id: \.self) { language in
                                Text(Locale.current.localizedString(forLanguageCode: language) ?? language).tag(language)
                            }
                        }
                        .labelsHidden()
                        .tint(Color.sdSecondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }

                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: settings.voiceAvailable ? "checkmark.circle.fill" : "info.circle")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(settings.voiceAvailable ? Color.sdGreen : Color.sdSecondary)
                    Text(voiceNote)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.sdSecondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 4)

                if let url = resolved.keyURL {
                    Link(destination: url) {
                        Label("获取 \(shortTitle(resolved)) API Key", systemImage: "arrow.up.right.square")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color.sdAccent)
                    }
                    .padding(.horizontal, 4)
                }

                Text("语音录音只会发送给你在这里选择的服务商，不会经过 SkyPilot 的服务器。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.sdTertiary)
                    .lineSpacing(2)
                    .padding(.horizontal, 4)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color.sdBackground.ignoresSafeArea())
        .navigationTitle("语音输入")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: settings.voiceProviderRaw) { _, _ in
            // The model ID lists differ per provider; keep the next selection predictable.
            let chosen = LLMSettings.defaultVoiceModel(for: settings.resolvedVoiceProvider)
            if settings.voiceModel.isEmpty || !LLMSettings.voiceModelSuggestions(for: settings.resolvedVoiceProvider).contains(settings.voiceModel) {
                if settings.voiceProviderRaw != "custom" { settings.voiceModel = chosen }
            }
        }
        .onChange(of: settings.shareVoiceScreen) { _, enabled in
            if !enabled { OmniChannel.shared.reset() }
        }
        .onChange(of: settings.earlyVoiceActions) { _, enabled in
            if !enabled { settings.shareVoiceScreen = false }
        }
        .onChange(of: settings.backgroundListeningEnabled) { _, enabled in
            guard agent.isRunning || agent.isStandby else { return }
            if enabled {
                listener.start()
            } else {
                if agent.isStandby { agent.leaveStandby() }
                listener.stop()
            }
        }
        .onAppear {
            if agent.isRunning || agent.isStandby { listener.start() }
        }
    }

    private func binding(forKeyOf provider: LLMProvider) -> Binding<String> {
        Binding(
            get: { settings.storedAPIKey(for: provider) },
            set: { settings.setStoredAPIKey($0, for: provider) }
        )
    }

    private func shortTitle(_ provider: LLMProvider) -> String {
        provider == .openAI ? "OpenAI" : provider.title
    }

    private var listenerStatusText: String {
        if !settings.backgroundListeningEnabled {
            return "已关闭：仍可点输入框里的麦克风，手动录一段话。"
        }
        if let error = listener.lastError { return error }
        if listener.isListening {
            if !listener.partialTranscript.isEmpty { return "正在听：\(listener.partialTranscript)" }
            if listener.isTranscribing { return "正在转写刚说的话…" }
            return "实时监听中 · 直接说新要求（任务结束或退出待命前麦克风会一直占用）"
        }
        if settings.voiceConfig == nil { return "配置好转写服务商、API Key 和模型后，任务开始时自动开启。" }
        return "等待任务开始或开启待命；开始后会自动开启后台监听。"
    }

    private var voiceNote: String {
        if !resolved.supportsVoiceTranscription {
            return "\(resolved.title) 目前没有语音转写接口。请选择阿里云百炼、OpenRouter、OpenAI（ChatGPT）或自定义兼容服务商。"
        }
        if resolved == .qwenRealtime || (resolved == .custom && LLMSettings.isQwenRealtimeModel(settings.voiceModel)) {
            if settings.voiceConfig?.realtimeURL == nil {
                return "请填写阿里云百炼 API Key；实时 WebSocket 端点会自动推导。"
            }
            if resolved == .qwenRealtime && settings.voiceModel == LLMSettings.omniModel {
                return "Omni 自动识别语言。切换模型后重新开启待命。可选「Omni 同步看屏」，试试「点右上角的搜索图标」。"
            }
            return "使用 \(settings.voiceModel) 实时转写。回到首页开启「待命」，或在任务进行时直接说话。输入框的麦克风只用于录制草稿。"
        }
        if settings.voiceConfig == nil {
            if resolved == .custom { return "请填写兼容 /audio/transcriptions 的 Base URL、模型和可选的 API Key。" }
            return settings.voiceProviderRaw.isEmpty
                ? "请先在「模型 API Key」中填写当前对话服务商的 Key。"
                : "请填写 \(resolved.title) 的 API Key。"
        }
        return "使用 \(resolved.title) 的 \(settings.voiceModel) 逐句转写。要边说边做，请选择阿里云百炼的 Qwen 实时语音模型。"
    }
}
