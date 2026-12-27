import Foundation

/// Each delta is a replacement snapshot. Only "text" is stable, "stash" is for display.
enum SpeechEvent: Equatable {
    case began(String)
    case partial(String, text: String, stash: String)
    case final(String, String)
    case failed(String, String)

    var id: String {
        switch self {
        case .began(let id), .partial(let id, _, _), .final(let id, _), .failed(let id, _): return id
        }
    }

    init?(qwen event: [String: Any]) {
        guard let id = event["item_id"] as? String, !id.isEmpty else { return nil }
        switch event["type"] as? String {
        case "input_audio_buffer.speech_started":
            self = .began(id)
        case "conversation.item.input_audio_transcription.delta":
            self = .partial(id, text: event["text"] as? String ?? "", stash: event["stash"] as? String ?? "")
        case "conversation.item.input_audio_transcription.completed":
            let text = (event["transcript"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            self = .final(id, text)
        case "conversation.item.input_audio_transcription.failed":
            let error = event["error"] as? [String: Any]
            self = .failed(id, error?["message"] as? String ?? "转写失败")
        default:
            return nil // In particular, never execute an assistant or ambient-audio transcript.
        }
    }
}

/// Pure, per-socket state. Resolve overlapping utterances in speaking order, even when
/// their finals arrive out of order. A late final cannot restart a stopped task.
struct SpeechBuffer {
    struct Item {
        let id: String
        let early: Bool
        var text = ""
        var preview = ""
        var final: String?
        var updated: Date
    }

    private var items: [Item] = []
    private var retired: [String] = []
    var preview: String { items.last?.preview ?? "" }
    var pending: Bool { !items.isEmpty }
    var blocking: Bool { items.contains(where: { $0.early }) }
    var draft: Item? {
        guard items.count == 1, let item = items.first, item.early, item.final == nil else { return nil }
        return item
    }

    func expired(at now: Date) -> [String] {
        items.filter { $0.final == nil && now.timeIntervalSince($0.updated) >= 15 }.map(\.id)
    }

    mutating func accept(_ event: SpeechEvent, early: Bool, now: Date = .now) -> [Item] {
        guard !retired.contains(event.id) else { return [] }
        let i = items.firstIndex { $0.id == event.id } ?? items.count
        if i == items.count { items.append(Item(id: event.id, early: early, updated: now)) }
        guard items[i].final == nil else { return [] }
        items[i].updated = now
        switch event {
        case .began: break
        case .partial(_, let text, let stash):
            items[i].text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            items[i].preview = text + stash
        case .final(_, let text): items[i].final = text
        case .failed: items[i].final = ""
        }
        var ready: [Item] = []
        while let first = items.first, first.final != nil {
            ready.append(items.removeFirst())
            retire(first.id)
        }
        return ready
    }

    mutating func discard() {
        for item in items { retire(item.id) }
        items.removeAll()
    }

    private mutating func retire(_ id: String) {
        retired.append(id)
        if retired.count > 64 { retired.removeFirst(retired.count - 64) }
    }
}

/// The only device operations allowed before the final transcript. No coordinates,
/// arbitrary bundle IDs, text entry, confirmations or fuzzy app matching.
enum VoiceNavigation: Equatable {
    case home
    case open(bundle: String, name: String)

    var label: String {
        switch self {
        case .home: return "回到主屏幕"
        case .open(_, let name): return "打开「\(name)」"
        }
    }

    private static func compact(_ value: String) -> String {
        value.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation }
    }

    // AppService sometimes returns English even on a Chinese system. Aliases are
    // matched only when that bundle actually appears in the installed-app list.
    private static let aliases = [
        "com.apple.Preferences": "设置", "com.apple.mobilenotes": "备忘录",
        "com.apple.MobileSMS": "信息", "com.apple.Maps": "地图", "com.apple.mobilecal": "日历",
        "com.apple.mobiletimer": "时钟", "com.apple.weather": "天气", "com.apple.mobileslideshow": "照片",
        "com.tencent.xin": "微信",
    ]

    static func canStart(_ text: String) -> Bool {
        let s = compact(text)
        guard s.count >= 3, !isCorrection(s) else { return false }
        return s.count >= 5 || ["打开", "进入", "启动", "回到", "返回", "回主", "用", "在", "去"].contains(where: s.hasPrefix)
    }

    static func isCorrection(_ text: String) -> Bool {
        let s = compact(text)
        return ["不", "别", "等一下", "取消", "算了", "停", "先等等", "改成", "换成", "假如", "如果", "怎么", "等我", "之前",
                "dont", "donot", "never", "instead", "stop", "cancel", "actually", "wait", "howto"].contains(where: s.contains)
    }

    /// Fast path for a direct command. Other wording goes to the navigation-only model.
    static func direct(_ text: String, apps: [String: String]) -> Self? {
        var s = compact(text)
        guard !isCorrection(s) else { return nil }
        for prefix in ["请", "麻烦", "你", "帮我", "给我", "先", "please"] where s.hasPrefix(prefix) {
            s.removeFirst(prefix.count)
        }
        if ["回到主屏幕", "返回主屏幕", "回主屏幕", "回到桌面", "返回桌面", "gohome"].contains(where: s.hasPrefix) {
            return .home
        }
        guard let verb = ["打开", "进入", "启动", "切换到", "open", "launch"].first(where: s.hasPrefix) else { return nil }
        let target = String(s.dropFirst(verb.count))
        return resolve(target, apps: apps, allowContinuation: true)
    }

    /// A model may suggest an app only if the owner named it. A guess at what the
    /// speaker might say next must never launch anything.
    static func suggested(_ reply: [String: Any], text: String, apps: [String: String]) -> Self? {
        guard !isCorrection(text), mentionsApp(text, apps: apps),
              let calls = reply["tool_calls"] as? [[String: Any]], calls.count == 1,
              let function = calls.first?["function"] as? [String: Any],
              function["name"] as? String == "open_app",
              let json = function["arguments"] as? String,
              let args = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let name = args["name"] as? String, compact(name).count >= 2,
              compact(text).contains(compact(name)) else { return nil }
        return resolve(compact(name), apps: apps, allowContinuation: false)
    }

    func matches(_ tool: String, args: [String: Any]) -> Bool {
        switch self {
        case .home: return tool == "home"
        case .open(let bundle, let name):
            guard tool == "open_app", let target = args["name"] as? String ?? args["bundle_id"] as? String else { return false }
            return target == bundle || Self.compact(target) == Self.compact(name)
                || Self.compact(target) == Self.aliases[bundle]
        }
    }

    static func mentionsApp(_ text: String, apps: [String: String]) -> Bool {
        let s = compact(text)
        guard s.count >= 5, ["打开", "启动", "帮我", "进入", "切到", "切换", "去", "在", "用", "到",
                             "open", "launch", "use", "goto", "switchto"].contains(where: s.contains)
        else { return false }
        return apps.contains { bundle, display in
            let name = compact(display)
            return (name.count >= 2 && s.contains(name)) || aliases[bundle].map { s.contains($0) } == true
        }
    }

    private static func resolve(_ target: String, apps: [String: String], allowContinuation: Bool) -> Self? {
        guard target.count >= 2 else { return nil }
        var names = apps.map { (bundle: $0.key, name: $0.value, key: compact($0.value)) }
        for (bundle, alias) in aliases {
            if let name = apps[bundle], compact(name) != alias { names.append((bundle, name, alias)) }
        }
        let matches = names.filter { app in
            guard app.key.count >= 2, app.key != "unknown", target.hasPrefix(app.key) else { return false }
            let rest = target.dropFirst(app.key.count)
            if rest.isEmpty {
                return !names.contains { $0.key != target && $0.key.hasPrefix(target) }
            }
            return allowContinuation && ["然后", "接着", "再", "帮我", "搜索", "搜一下", "查看", "找", "并", "给", "新建", "写", "and", "then"]
                .contains(where: rest.hasPrefix)
        }
        guard matches.count == 1, let app = matches.first else { return nil }
        return .open(bundle: app.bundle, name: app.name)
    }
}
