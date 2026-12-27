// Compile with StreamingSpeech.swift, VoiceScreen.swift and OmniProposal.swift.
import Foundation

@main
struct OmniProposalTests {
    static func main() {
        func response(_ text: String, status: String = "completed", itemStatus: String = "completed",
                      role: String = "assistant", kind: String = "message", partType: String = "text",
                      itemCount: Int = 1, partCount: Int = 1) -> [String: Any] {
            let part = ["type": partType, "text": text]
            let message: [String: Any] = [
                "id": "item1", "status": itemStatus, "role": role, "type": kind,
                "content": Array(repeating: part, count: partCount)
            ]
            return ["id": "resp1", "status": status, "output": Array(repeating: message, count: itemCount)]
        }
        let json = #"{"target":"搜索","x":900,"y":100}"#
        let search = OmniProposal.parse(response(json))!
        precondition(search.target == "搜索" && search.point == CGPoint(x: 0.9, y: 0.1))
        for label in ["搜索", "通讯录", "首页", "发现", "设置"] {
            let text = "请帮我点击\(label)按钮"
            let payload = "{\"y\": 520.5, \"x\": 375, \"target\": \"\(label)\"}"
            let candidate = OmniProposal.parse(response(payload))!
            precondition(candidate.target == label && candidate.agrees(with: text), text)
            precondition(OmniProposal.target(text) == label, text)
            precondition(candidate.point == CGPoint(x: 0.375, y: 0.5205))
        }
        for invalid in [[:], ["type": "response.done", "response": response(json)],
                        response(json, status: "cancelled"), response(json, itemStatus: "in_progress"),
                        response(json, role: "user"), response(json, kind: "function_call"),
                        response(json, itemCount: 0), response(json, itemCount: 2),
                        response(json, partCount: 2), response(json, partCount: 0),
                        response(json, partType: "audio"), response(json, partType: "input_text")] {
            precondition(OmniProposal.parse(invalid) == nil)
        }
        for invalid in ["", "null", "OK: " + json, json + json, "```json\n" + json + "\n```",
                        #"{"target":"确认","x":50,"y":100}"#, #"{"target":"搜索 ","x":50,"y":100}"#,
                        #"{"target":"搜索","x":400}"#, #"{"target":"搜索","x":500,"y":80,"tool":"tap"}"#,
                        #"{"target":"搜索","x":500,"x":900,"y":100}"#, #"{"target":"搜索","x":500,"y":100,}"#,
                        #"{"target":"搜索","x":"900","y":100}"#, #"{"target":"搜索","x":true,"y":100}"#,
                        #"{"target":"搜索","x":NaN,"y":100}"#, #"{"target":"搜索","x":900,"y":1e500}"#,
                        #"{"target":"搜索","x":0.90,"y":0.10}"#, #"{"target":"搜索","x":900,"y":1}"#,
                        #"{"target":"搜索","x":1001,"y":100}"#, #"{"target":"搜索","x":900,"y":-15}"#,
                        #"{"target":"搜索","x":900,"y":810}"#] {
            precondition(OmniProposal.parse(response(invalid)) == nil, invalid)
        }
        let left = OmniProposal.parse(response(#"{"target":"搜索","x":120,"y":85}"#))!
        let middle = OmniProposal.parse(response(#"{"target":"搜索","x":500,"y":501}"#))!
        for command in ["点一下搜索图标", "请点击搜索按钮", "点右上角的搜索图标", "按右上角搜索",
                        "帮我点一下右上角的搜索按钮吧！", "请你点击顶部的搜索图标。", "点击上方搜索"] {
            precondition(OmniProposal.target(command) == "搜索", command)
            precondition(search.agrees(with: command), command)
        }
        precondition(!search.agrees(with: "点一下左上角的搜索图标"))
        precondition(!search.agrees(with: "点一下设置"))
        precondition(left.agrees(with: "点左上角的搜索"))
        precondition(!left.agrees(with: "点右上角的搜索"))
        precondition(!middle.agrees(with: "点顶部搜索"))
        precondition(!middle.agrees(with: "点右上角搜索"))
        for invalid in ["点击发送", "点删除", "请点搜索结果", "搜索图标", "点搜索图标吗", "双击搜索图标",
                        "别点右上角的搜索图标", "我要取消点击搜索图标", "点一下搜索，然后帮我查小李",
                        "点击搜索再看", "点设置然后点击搜索图标", "点搜索图标并确认", "点右上角的设置",
                        "点击发现图标", "按右上角的付款按钮", "点击通讯录或搜索图标", "点搜索图标？",
                        "“点击搜索图标”", "点左上角右上角的搜索", "如果点一下搜索图标", "请点击搜索按钮并输入"] {
            precondition(OmniProposal.target(invalid) == nil && !search.agrees(with: invalid), invalid)
        }
        print("PASS OmniProposal")
    }
}
