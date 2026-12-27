import Foundation

@main struct VoicePipelineTests {
    static func main() {
        var audio = VoiceOnset()
        audio.observe(level: 0.08, start: 0, duration: 0.04)
        precondition(audio.take(at: 0.1) == nil)
        audio.observe(level: 0.6, start: 1.50, duration: 0.04)
        audio.observe(level: 0.6, start: 1.54, duration: 0.04)
        precondition(audio.take(at: 2) == 1.50)
        precondition(audio.take(at: 2) == nil)
        audio.observe(level: 0.55, start: 2, duration: 0.04)
        precondition(audio.take(at: 8) == nil)
        var clock = VoiceClock(id: "a", onset: 2, localAudio: 1.50, firstText: 3.035)
        let partial = clock.report(route: "本机", dispatched: 3.1, returned: 3.2)!
        precondition(partial.contains("1035 ms") && partial.contains("1600 ms") && partial.contains("说完前"))
        clock.final = 4
        clock.model = 4.1
        let final = clock.report(route: "模型", dispatched: 6.0, returned: 6.5)!
        for field in ["1035 ms", "2965 ms", "500 ms", "965 ms", "1900 ms"] {
            precondition(final.contains(field))
        }
        precondition(clock.report(route: "old", dispatched: 2, returned: 4) == nil)
        precondition(VoicePlan.shouldPrepare("帮我点左上角的头像"))
        precondition(!VoicePlan.shouldPrepare("帮我点取消"))
        precondition(VoicePlan.key("点左上角。") == VoicePlan.key("点左上角"))
        precondition(VoicePlan.key("点左上角？") != VoicePlan.key("点左上角"))
        precondition(VoiceScroll.command("帮我往下翻一页。") == .down)
        precondition(VoiceScroll.command("向下滑") == .up)
        for s in ["帮我下翻三次", "别向下滑", "向上滑？", "向上滑然后点赞", "先别上滑"] {
            precondition(VoiceScroll.command(s) == nil)
        }
        print("PASS VoicePipeline")
    }
}
