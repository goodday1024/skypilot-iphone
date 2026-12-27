// Compile together with iPhoneUse/Agent/StreamingSpeech.swift. No microphone, iOS SDK,
// live account or dependencies are required.
import Foundation

@main
struct StreamingSpeechTests {
    static func main() {
        let prefix = "conversation.item.input_audio_transcription."
        let delta = SpeechEvent(qwen: ["type": prefix + "delta", "item_id": "a", "text": "打开", "stash": "微信"])
        let final = SpeechEvent(qwen: ["type": prefix + "completed", "item_id": "a", "transcript": " 打开微信，然后搜索 "])
        precondition(delta == .partial("a", text: "打开", stash: "微信"))
        precondition(final == .final("a", "打开微信，然后搜索"))
        precondition(SpeechEvent(qwen: ["type": "input_audio_buffer.speech_started", "item_id": "a"]) == .began("a"))
        precondition(SpeechEvent(qwen: ["type": prefix + "delta", "text": "打开微信"]) == nil)
        precondition(SpeechEvent(qwen: ["type": "response.audio_transcript.delta", "item_id": "a"]) == nil)
        precondition(SpeechEvent(qwen: ["type": "conversation.item.ambient_audio_transcription.delta", "item_id": "a"]) == nil)

        let apps = ["com.tencent.xin": "WeChat", "com.apple.Preferences": "设置", "notes": "备忘录"]
        let chat = VoiceNavigation.open(bundle: "com.tencent.xin", name: "WeChat")
        var stream = SpeechBuffer()
        _ = stream.accept(.began("a"), early: true)
        precondition(stream.blocking)
        _ = stream.accept(delta!, early: true)
        precondition(stream.preview == "打开微信" && stream.draft?.text == "打开")
        precondition(VoiceNavigation.direct(stream.draft!.text, apps: apps) == nil)
        for text in ["打开微信", "打开微信", "打开微信，然后搜索"] {
            precondition(stream.accept(.partial("a", text: text, stash: ""), early: true).isEmpty)
            precondition(stream.draft?.text == text)
            precondition(VoiceNavigation.direct(stream.draft!.text, apps: apps) == chat)
        }
        precondition(stream.accept(final!, early: true).map(\.final) == ["打开微信，然后搜索"])
        precondition(stream.accept(final!, early: true).isEmpty)
        _ = stream.accept(delta!, early: true)
        precondition(!stream.pending && !stream.blocking)

        _ = stream.accept(.began("b"), early: true)
        _ = stream.accept(.began("c"), early: true)
        precondition(stream.draft == nil && stream.blocking)
        precondition(stream.accept(.final("c", "补充"), early: true).isEmpty)
        precondition(stream.accept(.final("b", "先说的"), early: true).map(\.final) == ["先说的", "补充"])
        _ = stream.accept(.began("d"), early: true)
        stream.discard()
        precondition(stream.accept(.final("d", "迟到的内容"), early: true).isEmpty)
        _ = stream.accept(.partial("e", text: "打开微信", stash: ""), early: false)
        precondition(!stream.blocking && stream.draft == nil && stream.preview == "打开微信")
        precondition(stream.accept(.final("e", "打开微信"), early: false).count == 1)
        let start = Date()
        _ = stream.accept(.began("f"), early: true, now: start)
        precondition(stream.expired(at: start.addingTimeInterval(16)) == ["f"])
        let failed = SpeechEvent(qwen: ["type": prefix + "failed", "item_id": "f", "error": ["message": "断开"]])
        precondition(stream.accept(failed!, early: true).first?.final == "" && !stream.blocking)

        precondition(VoiceNavigation.direct("请帮我打开设置", apps: apps) == .open(bundle: "com.apple.Preferences", name: "设置"))
        precondition(VoiceNavigation.direct("回到主屏幕", apps: apps) == .home)
        precondition(chat.matches("open_app", args: ["name": "微信"]))
        precondition(!chat.matches("open_app", args: ["name": "备忘录"]))
        for text in ["别打开微信", "打开备忘", "打开设置，不对", "如果打开设置", "do not open WeChat", "打开微信读书"] {
            precondition(VoiceNavigation.direct(text, apps: apps) == nil, text)
        }
        precondition(VoiceNavigation.direct("打开微信", apps: ["a":"微信", "b":"微信读书"]) == nil)
        precondition(VoiceNavigation.direct("打开微信", apps: ["a":"微信", "b":"微信"]) == nil)

        for tool in ["tap", "long_press", "swipe", "type", "paste", "ask_user_question", "done", "wait"] {
            precondition(!chat.matches(tool, args: ["name": "微信"]), tool)
        }
        let localized = [
            "com.tencent.xin": "微信", "com.apple.Preferences": "Settings",
            "com.apple.mobilenotes": "Notes", "com.taobao.taobao4iphone": "Taobao",
        ]
        let wechat = VoiceNavigation.open(bundle: "com.tencent.xin", name: "微信")
        let settings = VoiceNavigation.open(bundle: "com.apple.Preferences", name: "Settings")
        let notes = VoiceNavigation.open(bundle: "com.apple.mobilenotes", name: "Notes")
        let taobao = VoiceNavigation.open(bundle: "com.taobao.taobao4iphone", name: "Taobao")
        let requests: [(String, VoiceNavigation)] = [
            ("帮我在微信里找小李", wechat), ("用微信给", wechat), ("请你先帮我用微信发消息", wechat),
            ("去备忘录帮我写一段话", notes), ("帮我打开一下淘宝搜索", taobao), ("帮我到设置里看看", settings),
            ("我想在微信看看小李的消息", wechat), ("我要去备忘录写日记", notes), ("帮我在微信里找到小李", wechat),
            ("现在帮我把微信打开然后搜索", wechat), ("能帮我打开设置看看", settings),
            ("可以帮我在微信里查一下", wechat), ("I want to open WeChat and find Alice", wechat),
            ("Please open WeChat and find Alice", wechat), ("Switch to Notes then search", notes),
            ("回到主屏幕，然后再打开微信", .home),
        ]
        for (request, destination) in requests {
            precondition(VoiceNavigation.canStart(request), request)
            precondition(VoiceNavigation.direct(request, apps: localized) == destination, request)
            precondition(!destination.completesCommand(request, apps: localized), request)
        }
        for request in ["打开微信", "麻烦你帮我打开一下微信。", "please open WeChat", "切换到微信", "Go to WeChat",
                        "我想打开微信", "请帮忙打开微信一下", "把微信打开", "现在帮我把微信打开一下吧",
                        "帮我打开微信，谢谢", "麻烦打开微信吧", "打开微信 App", "I'd like to open WeChat", "Would you launch WeChat please"] {
            precondition(VoiceNavigation.direct(request, apps: localized) == wechat, request)
            precondition(VoiceNavigation.direct(request, apps: localized, final: true) == wechat, request)
            precondition(wechat.completesCommand(request, apps: localized), request)
            precondition(!notes.completesCommand(request, apps: localized), request)
        }
        precondition(VoiceNavigation.direct("我想打开设置", apps: localized) == settings)
        precondition(VoiceNavigation.direct("回桌面", apps: localized) == .home)
        precondition(VoiceNavigation.home.completesCommand("回到主屏幕。", apps: localized))
        precondition(wechat.matches("open_app", args: ["name": "WeChat"]))
        precondition(!wechat.completesCommand("打开微信然后", apps: localized))
        precondition(!wechat.completesCommand("用微信", apps: localized))
        for request in ["在微信里", "帮我搜索微信", "帮我在淘宝搜索微信", "先别用微信给他发", "打开微信，换成设置",
                        "如果打开微信", "帮我打开微信读书", "怎么打开微信", "打开微信之前", "她说过打开微信", "帮我输入打开微信",
                        "刚才他打开微信", "帮我记一句话，打开微信", "在微信里看到了消息", "在微信里给我发过文件",
                        "用微信给小李发了消息", "在微信里找过小李", "在微信里找到了小李", "在微信搜索过", "你打开微信了吗",
                        "我想把微信", "请把微信关掉", "我要是打开微信", "我想打开微信的话", "我想打开微信然后取消",
                        "“打开微信”", "「打开微信」", "我想说打开微信", "请你把微信打开之前先等一下",
                        "I don't want to open WeChat", "mention WeChat", "open WeChat?", "\"open WeChat\"",
                        "open WeChat and search if possible", "I want to open WeChat then stop"] {
            precondition(VoiceNavigation.direct(request, apps: localized) != wechat, request)
            precondition(VoiceNavigation.direct(request, apps: localized, final: true) != wechat, request)
            precondition(!wechat.completesCommand(request, apps: localized), request)
        }
        let ambiguous = ["com.tencent.xin": "WeChat", "reader": "微信读书"]
        precondition(VoiceNavigation.direct("打开微信", apps: ambiguous) == nil)
        precondition(VoiceNavigation.direct("打开微信", apps: ambiguous, final: true) == chat)
        precondition(chat.completesCommand("打开微信", apps: ambiguous))
        precondition(VoiceNavigation.direct("帮我在微信里找", apps: ambiguous) == chat)
        precondition(VoiceNavigation.direct("打开微信读书", apps: ambiguous) == .open(bundle: "reader", name: "微信读书"))
        precondition(VoiceNavigation.direct("帮我在微信里找", apps: ["other": "微信", "com.tencent.xin": "WeChat"]) == nil)
        precondition(VoiceNavigation.direct("打开微信", apps: ["a": "WeChat"]) == nil)
        let duplicate = ["com.tencent.xin": "WeChat", "other": "微信"]
        precondition(VoiceNavigation.direct("我想打开微信", apps: duplicate, final: true) == nil)
        precondition(!chat.completesCommand("我想打开微信", apps: duplicate))
        print("PASS StreamingSpeech")
    }
}
