import Foundation
@main struct OmniChannelTests {
    @MainActor static func main() async {
        let c = OmniChannel()
        let done: [String: Any] = ["type":"response.done", "response": [
            "id":"r", "status":"completed","output":[[
                "type":"message","status":"completed","role":"assistant","content":[
                    ["type":"text", "text": #"{"target":"搜索","x":820,"y":100}"#]
                ]]]]]
        c.begin("a")
        precondition(c.offer(for:"a") == nil)
        c.sent(Data([1]),for:"a")
        c.observe(["type":"input_audio_buffer.committed","item_id":"a"])
        c.observe(["type":"response.created","response":["id":"r"]])
        c.observe(done)
        precondition(c.offer(for:"b") == nil)
        var it = c.offer(for:"a")!.makeAsyncIterator()
        let first = await it.next()
        precondition(first?.proposal.agrees(with:"点右上角的搜索图标") == true && first?.image == Data([1]))
        precondition(c.offer(for:"a") == nil)
        c.begin("b")
        c.sent(Data([2]),for:"b")
        var stale = c.offer(for:"b")!.makeAsyncIterator()
        c.observe(["type":"input_audio_buffer.committed","item_id":"a"])
        c.observe(done)
        let dropped = await stale.next()
        precondition(dropped == nil)
        c.begin("c")
        c.sent(Data([3]),for:"c")
        var cancelled = c.offer(for:"c")!.makeAsyncIterator()
        c.begin("d")
        c.observe(done)
        let old = await cancelled.next()
        precondition(old == nil)
        c.reset()
        print("PASS OmniChannel")
    }
}
