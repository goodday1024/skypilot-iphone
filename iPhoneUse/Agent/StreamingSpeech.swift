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

    // AppService can return a localized or an English name. An alias is valid
    // only for an installed bundle. The display name remains canonical.
    private static let aliases = [
        "com.apple.Preferences": ["设置", "settings"],
        "com.apple.mobilenotes": ["备忘录", "notes"],
        "com.apple.MobileSMS": ["信息", "messages"],
        "com.apple.Maps": ["地图", "maps"],
        "com.apple.mobilecal": ["日历", "calendar"],
        "com.apple.mobiletimer": ["时钟", "clock"],
        "com.apple.weather": ["天气", "weather"],
        "com.apple.mobileslideshow": ["照片", "photos"],
        "com.apple.mobilesafari": ["safari", "safari浏览器"],
        "com.apple.reminders": ["提醒事项", "reminders"],
        "com.tencent.xin": ["微信", "wechat"],
        "com.taobao.taobao4iphone": ["淘宝", "手机淘宝", "taobao"],
        "com.tencent.mqq": ["qq"],
    ]

    private static let prefixes = ["请", "麻烦", "你", "帮我", "给我", "先", "我想要", "我想", "我要", "我需要", "帮忙",
                                   "现在", "可否", "可以帮我", "能帮我", "想要", "please", "canyou", "couldyou",
                                   "iwantto", "idliketo", "wouldyou", "ineedto"]
    private static let homes = ["回到主屏幕", "返回主屏幕", "回主屏幕", "回到桌面", "返回桌面", "回桌面",
                                "回到主屏", "返回主屏", "回主屏", "gohome", "gotohomescreen"]
    private static let launchVerbs = ["打开一下", "打开", "进入", "启动", "切换到", "切到", "转到", "前往", "去", "到",
                                      "open", "launch", "goto", "switchto"]
    private static let contextVerbs = ["在", "使用", "用", "通过", "use"]
    private static let continuations = ["然后", "接着", "再", "帮我", "搜", "看", "查", "找", "并", "给",
                                        "新建", "写", "发", "记录", "输入", "添加", "播放", "and", "then", "to", "search", "find"]
    private static let endings: Set<Substring> = ["", "一下", "一下吧", "吧", "谢谢", "一下谢谢", "please"]

    static func canStart(_ text: String) -> Bool {
        let s = compact(text)
        guard s.count >= 3, !isCorrection(text) else { return false }
        return s.count >= 5 || launchVerbs.contains(where: s.hasPrefix) || contextVerbs.contains(where: s.hasPrefix)
            || homes.contains(where: s.hasPrefix)
    }

    static func isCorrection(_ text: String) -> Bool {
        let s = compact(text)
        return text.contains(where: "？?「」『』“”‘’《》\"".contains)
            || text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("'")
            || text.lowercased().split(whereSeparator: { !$0.isLetter }).contains("if")
            || ["不", "别", "等一下", "取消", "算了", "停", "等等", "改成", "换成", "改为", "换个", "假如", "如果", "怎么",
                "如何", "等我", "之前", "暂缓", "先等", "提到", "说过", "教我", "要是", "的话", "假设", "dont", "donot", "never",
                "instead", "stop", "cancel", "actually", "wait", "howto", "before"].contains(where: s.contains)
    }

    /// Accept only a leading request, not an incidental app name elsewhere
    /// in a sentence. A bare preposition ("在微信里") still needs an action.
    static func direct(_ text: String, apps: [String: String], final: Bool = false) -> Self? {
        parse(text, apps: apps, standalone: false, final: final)
    }

    /// The full sentence needs no further work only for a standalone command.
    /// Always check the final text again, even after a successful early launch.
    func completesCommand(_ text: String, apps: [String: String]) -> Bool {
        Self.parse(text, apps: apps, standalone: true, final: true) == self
    }

    private static func parse(_ text: String, apps: [String: String], standalone: Bool, final: Bool) -> Self? {
        guard !isCorrection(text) else { return nil }
        var s = compact(text)[...]
        while let prefix = prefixes.first(where: s.hasPrefix) { s = s.dropFirst(prefix.count) }
        if let home = homes.first(where: s.hasPrefix) {
            let rest = s.dropFirst(home.count)
            return endings.contains(rest) || (!standalone && followsTarget(rest)) ? .home : nil
        }
        if s.hasPrefix("把") {
            return resolve(String(s.dropFirst()), apps: apps, final: final) { rest in
                guard let verb = ["打开", "启动"].first(where: rest.hasPrefix) else { return false }
                let tail = rest.dropFirst(verb.count)
                return endings.contains(tail) || (!standalone && followsTarget(tail))
            }
        }
        let launch = launchVerbs.first(where: s.hasPrefix)
        guard let verb = launch ?? contextVerbs.first(where: s.hasPrefix), !standalone || launch != nil else { return nil }
        let target = String(s.dropFirst(verb.count))
        return resolve(target, apps: apps, final: final) { rest in
            if launch != nil && (endings.contains(rest) || rest == "app" || rest == "应用") { return true }
            return !standalone && followsTarget(rest)
        }
    }

    private static func followsTarget(_ rest: Substring) -> Bool {
        let location = ["里面", "里", "上", "中"].first(where: rest.hasPrefix)
        let action = rest.dropFirst(location?.count ?? 0)
        if ["看", "看到", "搜", "搜到", "搜索", "查", "查到", "找", "找到", "新建", "记录", "写", "输入",
            "添加", "播放", "发", "发送"].contains(where: { verb in
                guard action.hasPrefix(verb), let tense = action.dropFirst(verb.count).first else { return false }
                return tense == "了" || tense == "过"
            }) { return false }
        if action.hasPrefix("给"), ["发过", "发了", "发送过", "发送了"].contains(where: action.contains) { return false }
        return continuations.contains(where: action.hasPrefix)
    }

    func matches(_ tool: String, args: [String: Any]) -> Bool {
        switch self {
        case .home: return tool == "home"
        case .open(let bundle, let name):
            guard tool == "open_app", let target = args["name"] as? String ?? args["bundle_id"] as? String else { return false }
            let key = Self.compact(target)
            return target == bundle || key == Self.compact(name) || Self.aliases[bundle]?.contains(key) == true
        }
    }

    private static func resolve(_ target: String, apps: [String: String], final: Bool, accepts: (Substring) -> Bool) -> Self? {
        guard target.count >= 2 else { return nil }
        var match: Self?
        var longerNames = Set<String>()
        for (bundle, name) in apps {
            let app = Self.open(bundle: bundle, name: name)
            for key in [compact(name)] + (aliases[bundle] ?? []) where key.count >= 2 && key != "unknown" {
                // “打开微信” could still become “打开微信读书”. Once the sentence ends,
                // a unique exact name is sufficient even if a longer app is installed.
                if !final, key != target, key.hasPrefix(target) { longerNames.insert(bundle) }
                guard target.hasPrefix(key), accepts(target.dropFirst(key.count)) else { continue }
                if let match, match != app { return nil }
                match = app
            }
        }
        guard case .open(let bundle, _) = match, longerNames.allSatisfy({ $0 == bundle }) else { return nil }
        return match
    }
}
