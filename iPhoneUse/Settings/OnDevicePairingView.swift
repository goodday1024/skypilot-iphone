import SwiftUI

/// iOS 27+ direct pairing: read the six-digit code in our local notification and enter it
/// in Settings → Privacy & Security → Developer Mode → Pair with SkyPilot.
struct OnDevicePairingView: View {
    @ObservedObject private var manager = OnDevicePairingManager.shared
    let onPaired: () -> Void
    @State private var reportedSuccess = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("不需要 Mac 或导入文件", systemImage: "wifi")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Color.sdText)
                        Text("iOS 27 可以让这台设备从「设置」主动连到同一个 App 的配对服务。配对后会生成新的 pairingFile.plist 并保存在本机。")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.sdSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(14)
                }

                SettingsCard {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("操作步骤")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Color.sdText)
                        Text("1. 确认已连接 Wi‑Fi，点下面的「开始配对」。")
                        Text("2. 切到系统 **设置 → 隐私与安全性 → 开发者模式**。")
                        Text("3. 在「配对」下方点 **SkyPilot**（或 Pair with SkyPilot）。")
                        Text("4. 系统要求配对码时，输入通知里的 6 位数字。")
                        Text("5. 完成后回到 SkyPilot；配对文件自动保存。")
                    }
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.sdSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                }

                statusCard
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Color.sdBackground.ignoresSafeArea())
        .navigationTitle("本机配对")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: manager.phase) { _, newPhase in
            if case .success = newPhase { reportSuccess() }
        }
        .onAppear {
            if case .success = manager.phase { reportSuccess() }
        }
        .onDisappear {
            if manager.isActive { manager.cancel() }
        }
    }

    @ViewBuilder private var statusCard: some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 10) {
                switch manager.phase {
                case .idle:
                    Text("准备好后开始配对。首次使用会请求本地网络和通知权限。")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.sdSecondary)
                    startButton("开始配对")
                case .preparing:
                    HStack(spacing: 9) {
                        ProgressView()
                        Text("正在生成新的配对身份…")
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.sdText)
                case .waiting:
                    HStack(spacing: 9) {
                        ProgressView()
                        Text("等待系统设置连接…")
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.sdText)
                    Text("现在切到 设置 → 隐私与安全性 → 开发者模式，在「配对」下点 SkyPilot。本 App 会在后台等待，请不要手动退出。")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.sdSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(manager.published ? "Bonjour 服务已广播" : "正在广播配对服务…")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(manager.published ? Color.sdGreen : Color.sdSecondary)
                    if let attemptError = manager.lastAttemptError {
                        Text("上次尝试未完成：\(attemptError)")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.sdOrange)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("配对服务仍在广播，等系统再次连接或重新点选 Pair with SkyPilot。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.sdSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    cancelButton
                case .connecting:
                    HStack(spacing: 9) {
                        ProgressView()
                        Text("设备已连接，正在配对…")
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.sdText)
                case .pin(let code):
                    VStack(alignment: .leading, spacing: 4) {
                        Text("在系统设置中输入这个配对码")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.sdText)
                        Text(code)
                            .font(.system(size: 38, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color.sdText)
                            .textSelection(.enabled)
                        Text("配对码也会通过本地通知显示在系统设置上方。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.sdSecondary)
                    }
                case .success:
                    Label("配对成功", systemImage: "checkmark.seal.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Color.sdGreen)
                    Text("新的 pairingFile.plist 已保存到 App 的 Documents 文件夹。回到首页即可用新配对连接这台设备。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.sdSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    startButton("再次配对（生成新身份）")
                case .failed(let message):
                    Label("配对没有完成", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.sdRed)
                    Text(message)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.sdSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    startButton("重试")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
        }
    }

    private func startButton(_ title: String) -> some View {
        Button(title) {
            OnDevicePairingManager.shared.start()
        }
        .buttonStyle(.borderedProminent)
        .tint(Color.sdText)
        .foregroundStyle(Color.sdBackground)
        .disabled(manager.isActive)
    }

    private var cancelButton: some View {
        Button("取消配对", role: .cancel) {
            manager.cancel()
        }
        .font(.system(size: 12.5, weight: .semibold))
    }

    private func reportSuccess() {
        guard !reportedSuccess else { return }
        reportedSuccess = true
        onPaired()
    }
}
