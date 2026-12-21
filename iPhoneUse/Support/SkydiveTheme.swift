import SwiftUI
import UIKit

private extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xff) / 255,
                  green: CGFloat((hex >> 8) & 0xff) / 255,
                  blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
    }
}

extension Color {
    init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(uiColor: UIColor(hex: hex, alpha: alpha))
    }

    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }

    static let sdBackground = dynamic(0xFFFFFF, 0x0D0D0F)
    static let sdSidebar = dynamic(0xF7F7F5, 0x151517)
    static let sdSurface = dynamic(0xF6F6F4, 0x1A1A1D)
    static let sdSurfaceStrong = dynamic(0xEEEEEC, 0x232326)
    static let sdCard = dynamic(0xFFFFFF, 0x161618)
    static let sdBubble = dynamic(0xF1F1EF, 0x242427)
    static let sdText = dynamic(0x171717, 0xF5F5F3)
    static let sdSecondary = dynamic(0x70706E, 0xA6A6A2)
    static let sdTertiary = dynamic(0x9B9B98, 0x71716F)
    static let sdBorder = dynamic(0xE9E9E5, 0x2B2B2F)
    static let sdHairline = dynamic(0xF0F0ED, 0x252528)
    static let sdAccent = Color(hex: 0x2D6BFF)
    static let sdAccentSoft = dynamic(0xEAF1FF, 0x192744)
    static let sdGreen = Color(hex: 0x1D9A63)
    static let sdGreenSoft = dynamic(0xE7F6EE, 0x142C21)
    static let sdOrange = Color(hex: 0xBE7B19)
    static let sdRed = Color(hex: 0xCE4747)
    static let sdRedSoft = dynamic(0xFDEDED, 0x301C1C)
    static let sdShadow = Color(hex: 0x000000, alpha: 0.07)
}

/// The blue-orb mark used on the home screen, in the sidebar and for empty states.
struct SkydiveMark: View {
    var size: CGFloat = 36

    var body: some View {
        Image("SkydiveMark")
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct SDSectionTitle: View {
    let title: String
    var trailing: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.sdSecondary)
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.sdTertiary)
            }
        }
        .padding(.horizontal, 4)
    }
}

/// Lightweight version of the round icon button used in the Codex mobile header.
struct SDCircleButton: View {
    let symbol: String
    var label: String
    var size: CGFloat = 38
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(Color.sdText)
                .frame(width: size, height: size)
                .background(Color.sdSurface, in: Circle())
                .overlay(Circle().stroke(Color.sdHairline, lineWidth: 0.8))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Small neutral capsule used for metadata (model, connection, steps).
struct SDMetaPill: View {
    let text: String
    var dot: Color? = nil
    var symbol: String? = nil
    var tint: Color = .sdSecondary

    var body: some View {
        HStack(spacing: 5) {
            if let dot {
                Circle().fill(dot).frame(width: 5, height: 5)
            }
            if let symbol {
                Image(systemName: symbol).font(.system(size: 9.5, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Color.sdSurface, in: Capsule())
        .overlay(Capsule().stroke(Color.sdHairline, lineWidth: 0.7))
    }
}

@MainActor
extension RunRecord {
    var isLive: Bool { PhoneAgent.shared.liveRun?.id == id && PhoneAgent.shared.isRunning }
    var isSuccessful: Bool { outcome.hasPrefix("done: ") }
    var wasStopped: Bool { outcome == "stopped" }
    var isErrored: Bool { outcome.hasPrefix("error:") || outcome.hasPrefix("gave up") }
    var isInProgress: Bool { outcome == "running" || isLive }

    var stateLabel: String {
        if isInProgress { return "正在操作" }
        if isSuccessful { return "已完成" }
        if wasStopped { return "已停止" }
        if isErrored { return "未完成" }
        return "已记录"
    }

    var stateSymbol: String {
        if isInProgress { return "circle.dotted" }
        if isSuccessful { return "checkmark.circle.fill" }
        if wasStopped { return "stop.circle" }
        if isErrored { return "exclamationmark.circle" }
        return "circle"
    }

    var stateTint: Color {
        if isInProgress { return .sdAccent }
        if isSuccessful { return .sdGreen }
        if isErrored { return .sdOrange }
        if wasStopped { return .sdTertiary }
        return .sdSecondary
    }

    /// The summary the model passed to `done`, falling back to the log for older runs.
    var summary: String {
        if isSuccessful { return String(outcome.dropFirst(6)) }
        if isErrored { return String(outcome.dropFirst(outcome.hasPrefix("error: ") ? 7 : 0)) }
        return outcome
    }
}

/// A short single-line title derived from the prompt, like Codex thread names.
/// "iPhone" or "iPad", for user-facing copy that adapts across the universal build.
var sdDeviceName: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }

func sdTaskTitle(_ prompt: String, limit: Int = 26) -> String {
    let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    let first = trimmed.split(whereSeparator: \.isNewline).first.map(String.init) ?? trimmed
    guard first.count > limit else { return first }
    return String(first.prefix(max(1, limit - 1))).trimmingCharacters(in: .whitespaces) + "…"
}

func sdLocalizedConnectionMessage(_ message: String) -> String {
    let map = [
        "Starting VPN…": "正在启动本机 VPN…",
        "Connecting to this iPhone…": "正在连接此 iPhone…",
        "Turning cellular data off…": "正在暂时关闭蜂窝数据…",
        "Downloading developer disk image…": "正在下载开发者磁盘映像…",
        "Mounting developer disk image…": "正在挂载开发者磁盘映像…",
    ]
    return map[message] ?? message
}
