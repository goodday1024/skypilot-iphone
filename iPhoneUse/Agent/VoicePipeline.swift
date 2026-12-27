import Foundation

/// Monotonic timestamps for one input item. None of these measure app render completion.
struct VoiceClock {
    let id: String
    let onset: TimeInterval?
    var localAudio: TimeInterval?
    var firstText: TimeInterval?
    var final: TimeInterval?
    var model: TimeInterval?

    func report(route: String, dispatched: TimeInterval, returned: TimeInterval) -> String? {
        guard let first = firstText, first <= dispatched, returned >= dispatched else { return nil }
        func ms(_ value: TimeInterval) -> String { "\(Int((value * 1000).rounded())) ms" }
        var lines: [String] = []
        if let localAudio, localAudio <= first {
            lines.append("本机声音起点估算 → 发出操作 " + ms(dispatched - localAudio))
        }
        if let onset, onset <= first {
            lines.append("服务端检测到说话 → 首段文字 " + ms(first - onset))
        }
        var breakdown = ["首段文字 → 发出操作 " + ms(dispatched - first)]
        if let final, final <= dispatched {
            breakdown.append("等整句 " + ms(max(0, final - first)))
        } else {
            breakdown.append("说完前已发出")
        }
        lines.append(breakdown.joined(separator: " · "))
        if let model, model <= dispatched { lines.append("视觉请求 → 发出操作 " + ms(dispatched - model)) }
        lines.append("设备接口返回用时 " + ms(returned - dispatched))
        return route + "\n" + lines.joined(separator: "\n")
    }
}

/// RMS-based onset estimate at the microphone, independent of the WebSocket.
/// Never use this estimate to dispatch an action or to delimit a voice command.
struct VoiceOnset {
    private var lastLoud: TimeInterval?
    private var onset: TimeInterval?
    mutating func observe(level: Float, start: TimeInterval, duration: TimeInterval) {
        guard level >= 0.27 else { return }
        if let lastLoud, start - lastLoud < 0.35 {
            if onset == nil { onset = lastLoud }
        } else {
            onset = start
        }
        lastLoud = start + duration
    }
    mutating func take(at now: TimeInterval) -> TimeInterval? {
        defer { self = VoiceOnset() }
        guard let onset, onset <= now, now - onset < 2.0, let lastLoud, now - lastLoud < 0.8 else { return nil }
        return onset
    }
}

enum VoiceScroll: Equatable {
    case down, up
    /// Wait for a final before scrolling. No guessed counts or horizontal gestures.
    static func command(_ text: String) -> Self? {
        guard !VoiceNavigation.isCorrection(text) else { return nil }
        var s = text.filter { !$0.isWhitespace }.trimmingCharacters(in: .punctuationCharacters)[...]
        for v in ["请", "你", "帮我"] where s.hasPrefix(v) { s = s.dropFirst(v.count) }
        switch s {
        case "往下翻", "向下翻", "下翻", "往下翻一页", "向下翻一页", "往下滚动", "向下滚动", "上滑", "向上滑", "往上滑", "上滑一下": return .down
        case "往上翻", "向上翻", "上翻", "往上翻一页", "向上翻一页", "往上滚动", "向上滚动", "下滑", "向下滑", "往下滑", "下滑一下": return .up
        default: return nil
        }
    }
}

/// Only the same complete instruction may reuse work done while the owner spoke.
enum VoicePlan {
    static func key(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "。！!")))
    }
    static func shouldPrepare(_ text: String) -> Bool {
        let s = key(text)
        guard s.count >= 5, !VoiceNavigation.isCorrection(s),
              VoiceScroll.command(s) == nil, VoiceScreen.target(s) == nil else { return false }
        return ["点", "帮我点", "请点", "长按", "向下翻", "向上翻", "往下翻", "往上翻",
                "帮我找", "帮我看", "查一下", "搜一下", "搜索", "看看", "tap ", "scroll "]
            .contains(where: s.lowercased().hasPrefix)
    }
}
