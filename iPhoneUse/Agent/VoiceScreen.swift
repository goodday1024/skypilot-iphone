import Foundation
#if canImport(Vision)
import CoreML
import Vision
#endif

/// Match only explicit requests for a small set of visible navigation labels.
/// A miss leaves the action to the normal, full-utterance decision path.
enum VoiceScreen {
    private static let labels = ["搜索", "通讯录", "设置", "首页", "发现"]

    static func target(_ text: String) -> String? {
        parse(text)?.label
    }

    static func completes(_ text: String, target: String) -> Bool {
        guard let command = parse(text) else { return false }
        return command.label == target && command.standalone
    }

    private static func parse(_ text: String) -> (label: String, standalone: Bool)? {
        guard !VoiceNavigation.isCorrection(text) else { return nil }
        let compact = text.filter { !$0.isWhitespace }
        var words = compact.trimmingCharacters(in: CharacterSet(charactersIn: "，,。.!！"))[...]
        for choices in [["麻烦", "请"], ["你"], ["先"], ["帮我", "给我"], ["先"]] {
            if let prefix = choices.first(where: words.hasPrefix) { words = words.dropFirst(prefix.count) }
        }
        let verbs = ["点击一下", "轻点一下", "点一下", "按一下", "点击", "单击", "轻点", "点按", "点", "按"]
        guard let verb = verbs.first(where: words.hasPrefix) else { return nil }
        words = words.dropFirst(verb.count)
        guard let label = labels.first(where: words.hasPrefix) else { return nil }
        words = words.dropFirst(label.count)
        if words.hasPrefix("按钮") { words = words.dropFirst(2) }
        if words.isEmpty || words == "吧" { return (label, true) }

        // The following clause belongs to the model after the final transcript.
        if words.first == "，" || words.first == "," { words = words.dropFirst() }
        guard let join = ["然后", "接着", "再"].first(where: words.hasPrefix) else { return nil }
        words = words.dropFirst(join.count)
        if words.hasPrefix("再") { words = words.dropFirst() }
        if words.hasPrefix("帮我") { words = words.dropFirst(2) }
        guard words.isEmpty || ["找", "查", "看", "搜一下"].contains(where: words.hasPrefix),
              !labels.contains(where: { words.contains($0) }),
              !["错了", "还是", "或者", "改", "换", "点", "按", "发送", "删除", "确认", "付款", "支付", "购买"]
                .contains(where: { words.contains($0) }) else { return nil }
        return (label, false)
    }

    struct Observation {
        let text: String
        let confidence: Float
        let box: CGRect
    }

    /// Vision boxes are normalized relative to the bottom left. HID uses the top left.
    /// Count duplicate labels even when one of them falls below the confidence cutoff.
    static func point(for target: String, observations: [Observation]) -> CGPoint? {
        guard labels.contains(target) else { return nil }
        let matches = observations.filter { $0.text.filter { !$0.isWhitespace } == target }
        guard matches.count == 1, let match = matches.first, match.confidence >= 0.90 else { return nil }
        let box = match.box
        guard !box.isEmpty, CGRect(x: 0, y: 0, width: 1, height: 1).contains(box),
              box.width <= 0.4, box.height <= 0.1,
              (0.03...0.97).contains(box.midY), (0.02...0.98).contains(box.midX) else { return nil }
        // A keyboard return key marked “搜索” can submit text.
        if target == "搜索" && box.midX > 0.7 && box.midY < 0.33 { return nil }
        return CGPoint(x: box.midX, y: 1 - box.midY)
    }

    static func locate(_ target: String, in jpeg: Data) throws -> CGPoint? {
        #if canImport(Vision)
        guard #available(iOS 17, macOS 14, *), labels.contains(target), !jpeg.isEmpty else { return nil }
        let request = VNRecognizeTextRequest()
        // Some Vision revisions only support Chinese on the accurate path.
        request.recognitionLevel = .fast
        if !(try request.supportedRecognitionLanguages()).contains("zh-Hans") {
            request.recognitionLevel = .accurate
        }
        let languages = try request.supportedRecognitionLanguages()
        guard languages.contains("zh-Hans") else { return nil }
        request.recognitionLanguages = ["zh-Hans", "en-US"].filter(languages.contains)
        request.usesLanguageCorrection = false
        // SkyPilot is in the background while another app is visible.
        for (stage, devices) in try request.supportedComputeStageDevices {
            guard let cpu = devices.first(where: { if case .cpu = $0 { return true }; return false }) else {
                return nil
            }
            request.setComputeDevice(cpu, for: stage)
        }
        try Task.checkCancellation()
        try VNImageRequestHandler(data: jpeg, options: [:]).perform([request])
        let observations = (request.results ?? []).compactMap { result -> Observation? in
            guard let candidate = result.topCandidates(1).first else { return nil }
            return Observation(text: candidate.string, confidence: candidate.confidence, box: result.boundingBox)
        }
        return point(for: target, observations: observations)
        #else
        return nil
        #endif
    }
}
