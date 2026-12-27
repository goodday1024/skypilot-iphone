// Compile with StreamingSpeech.swift and VoiceScreen.swift. No device or OCR model needed.
import Foundation

@main
struct VoiceScreenTests {
    static func main() {
        for (text, label) in [("点一下搜索", "搜索"), ("按搜索", "搜索"), ("点击设置", "设置"),
                              ("点一下通讯录。", "通讯录"), ("请你帮我先轻点 首页 按钮吧！", "首页"),
                              ("麻烦你按一下发现", "发现")] {
            precondition(VoiceScreen.target(text) == label, text)
            precondition(VoiceScreen.completes(text, target: label), text)
            precondition(!VoiceScreen.completes(text, target: "其他"), text)
        }
        for text in ["点一下搜索，然后帮我查…", "按搜索接着找小王", "点击搜索，再看看", "点搜索然后"] {
            precondition(VoiceScreen.target(text) == "搜索", text)
            precondition(!VoiceScreen.completes(text, target: "搜索"), text)
        }
        for text in ["搜索", "按", "点搜", "搜索搜索", "点一下搜索结果", "长按设置", "点击设置吗？",
                     "点击搜索前", "不要点首页", "别点击设置", "点首页不对", "按搜索，换成设置",
                     "如何点击搜索", "他让我点搜索", "输入点搜索", "假如按搜索", "点击搜索或设置",
                     "按搜索然后点搜索", "按搜索然后查设置", "点击发送", "点击删除", "点付款",
                     "点确认", "点击购买", "按确定", "点击继续", "点搜索，然后帮我付款"] {
            precondition(VoiceScreen.target(text) == nil, text)
        }

        func line(_ text: String, _ confidence: Float = 0.98, x: CGFloat = 0.2, y: CGFloat = 0.8) -> VoiceScreen.Observation {
            .init(text: text, confidence: confidence, box: CGRect(x: x, y: y, width: 0.10, height: 0.04))
        }
        let point = VoiceScreen.point(for: "搜索", observations: [line("搜 索"), line("设置")])!
        precondition(abs(point.x - 0.25) < 0.0001 && abs(point.y - 0.18) < 0.0001)
        for lines in [[], [line("搜索结果")], [line("搜索", 0.65)], [line("搜索"), line("搜索", 0.1)],
                      [line("搜索"), line("搜索", x: 0.7)], [line("搜索", x: 0.95)],
                      [line("搜索", y: 0.0)], [line("搜索", x: 0.8, y: 0.15)]] {
            precondition(VoiceScreen.point(for: "搜索", observations: lines) == nil)
        }
        precondition(VoiceScreen.point(for: "发送", observations: [line("发送")]) == nil)
        print("PASS VoiceScreen")
    }
}
