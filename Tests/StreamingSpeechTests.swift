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

        func reply(_ name: String, _ app: String) -> [String: Any] {
            ["tool_calls": [["function": ["name": name, "arguments": "{\"name\":\"\(app)\"}"]]]]
        }
        let text = "帮我在微信里找"
        precondition(VoiceNavigation.suggested(reply("open_app", "微信"), text: text, apps: apps) == chat)
        precondition(VoiceNavigation.suggested(reply("open_app", "设置"), text: text, apps: apps) == nil)
        precondition(VoiceNavigation.suggested(reply("open_app", "微信"), text: "先别打开微信", apps: apps) == nil)
        for tool in ["tap", "long_press", "swipe", "type", "paste", "ask_user_question", "done", "wait"] {
            precondition(VoiceNavigation.suggested(reply(tool, "微信"), text: text, apps: apps) == nil, tool)
        }
        print("PASS StreamingSpeech")
    }
}
