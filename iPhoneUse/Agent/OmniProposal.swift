import Foundation

/// A single navigation candidate from response.done.response. The caller still
/// has to bind it to the utterance and verify the screen before dispatch.
struct OmniProposal {
    let target: String
    let point: CGPoint

    private struct Payload: Decodable {
        let target: String
        let x: Double
        let y: Double
    }

    static func parse(_ response: [String: Any]) -> OmniProposal? {
        guard response["status"] as? String == "completed",
              let items = response["output"] as? [[String: Any]], items.count == 1,
              let item = items.first, item["type"] as? String == "message",
              item["status"] as? String == "completed", item["role"] as? String == "assistant",
              let parts = item["content"] as? [[String: Any]], parts.count == 1,
              let part = parts.first, part.count == 2, part["type"] as? String == "text",
              let text = part["text"] as? String, text.utf8.count <= 256 else { return nil }

        // All three fields are required and none can contain a colon or comma.
        // JSONDecoder alone ignores unknown keys and collapses duplicate keys.
        guard text.filter({ $0 == ":" }).count == 3, text.filter({ $0 == "," }).count == 2,
              let payload = try? JSONDecoder().decode(Payload.self, from: Data(text.utf8)),
              ["搜索", "通讯录", "首页", "发现", "设置"].contains(payload.target),
              payload.x.isFinite, payload.y.isFinite,
              (20...980).contains(payload.x), (30...970).contains(payload.y) else { return nil }
        // A “搜索” key at the bottom right could submit text instead of navigating.
        if payload.target == "搜索", payload.x >= 700, payload.y >= 670 { return nil }
        return OmniProposal(target: payload.target, point: CGPoint(x: payload.x / 1000, y: payload.y / 1000))
    }

    static func target(_ text: String) -> String? {
        request(text)?.label
    }

    func agrees(with text: String) -> Bool {
        guard let command = Self.request(text), command.label == target else { return false }
        switch command.region {
        case .any: return true
        case .top: return point.y <= 1.0 / 3
        case .topLeft: return point.y <= 1.0 / 3 && point.x <= 1.0 / 3
        case .topRight: return point.y <= 1.0 / 3 && point.x >= 2.0 / 3
        }
    }

    private enum Region { case any, top, topLeft, topRight }

    private static func request(_ text: String) -> (label: String, region: Region)? {
        if let label = VoiceScreen.target(text), VoiceScreen.completes(text, target: label) {
            return (label, .any)
        }

        // Only search may be requested by icon or by screen position. Remove
        // those exact suffixes and reuse the standalone navigation grammar.
        var words = text.filter { !$0.isWhitespace }
            .trimmingCharacters(in: CharacterSet(charactersIn: "，,。.!！"))[...]
        if words.hasSuffix("吧") { words = words.dropLast() }
        guard let suffix = ["搜索图标", "搜索按钮", "搜索"].first(where: words.hasSuffix) else { return nil }
        words = words.dropLast(suffix.count)
        let positions: [(String, Region)] = [
            ("右上角", .topRight), ("左上角", .topLeft), ("上方", .top), ("顶部", .top)
        ]
        let head = words.hasSuffix("的") ? words.dropLast() : words
        var region = Region.any
        if let (position, area) = positions.first(where: { head.hasSuffix($0.0) }) {
            words = head.dropLast(position.count)
            region = area
        } else if suffix != "搜索图标" { return nil }
        guard VoiceScreen.completes(String(words) + "搜索", target: "搜索") else { return nil }
        return ("搜索", region)
    }
}
