//
//  Decide.swift
//  iPhoneUse
//
//  One agent step without the device: (task, chat history, screenshot, apps) -> one tool call.
//  PhoneAgent.loop calls it on the phone; scripts/eval.sh calls the same code on the Mac against
//  saved screenshots (evals/). Keep it free of UIKit and device code so both can compile it.
//

import Foundation
import ImageIO

enum Decide {
    struct Decision {
        /// Assistant message with (usually) one tool call; already appended to `messages`.
        var reply: [String: Any]
        /// The screenshot as the model saw it; tool call coordinates are pixels in `image.size`.
        var image: (data: Data, size: CGSize)
        var timing: String
        /// Service tier OpenRouter reports it used ("fast" when the fast tier served the request).
        var tier: String
    }

    /// Long-edge limits for the screenshot the vision model gets. An iPhone screenshot at
    /// 450 wide is ~1000 tall, which these preserve; an iPad's wide 4:3 screenshot is allowed
    /// enough pixels to read its small controls and return accurate coordinates instead of
    /// trying to hit targets from a 450x310 image.
    static let maxImageWidth: CGFloat = 900
    static let maxImageHeight: CGFloat = 1000

    /// OpenRouter cost of every request so far, in USD, from each response's `usage.cost`.
    // ponytail: unsynchronized global, fine while decisions run one at a time; per-call results if they go parallel.
    nonisolated(unsafe) static var spent = 0.0
    nonisolated(unsafe) static var reasoningRequired: Set<String> = []
    nonisolated(unsafe) static var reasoningUnsupported: Set<String> = []

    /// The conversation a run starts with. The installed apps are not listed (706 apps were ~13k
    /// tokens a step); `open_app` takes a name and `appBundleID` resolves it on the phone.
    static func firstMessages(task: String, config: LLMConfig) -> [[String: Any]] {
        [
            ["role": "system", "content": config.systemPrompt],
            ["role": "user", "content": "Task: \(task)"],
        ]
    }

    /// Bundle id for an app name as the model wrote it: exact, then prefix, then substring
    /// (case-insensitive), or a bundle id itself. nil if nothing matches.
    static func appBundleID(_ name: String, in apps: [String: String]) -> String? {
        let n = name.trimmingCharacters(in: .whitespaces).lowercased()
        if apps[name] != nil { return name }
        for match in [{ (a: String) in a == n }, { $0.hasPrefix(n) }, { $0.contains(n) }] {
            if let hit = apps.filter({ match($0.value.lowercased()) }).min(by: { $0.value.count < $1.value.count }) { return hit.key }
        }
        return nil
    }

    /// For the error when `appBundleID` finds nothing: names sharing a word with `name`.
    static func similarApps(_ name: String, in apps: [String: String]) -> [String] {
        let words = Set(name.lowercased().split(separator: " ").map(String.init))
        return apps.values.filter { !words.isDisjoint(with: $0.lowercased().split(separator: " ").map(String.init)) }.sorted().prefix(10).map { $0 }
    }

    /// Adds the screenshot (full-size PNG/JPEG) to `messages`, asks the model, appends its reply.
    static func next(task: String, messages: inout [[String: Any]], screenshot raw: Data, step: Int,
                     config: LLMConfig, ownerNotes: [String] = [], navigationOnly: Bool = false) async throws -> Decision {
        let image = try shrink(raw)
        dropOldImages(&messages, keep: 2)
        var note = ""
        if !ownerNotes.isEmpty {
            note = "\nThe owner added while you were working (follow this, and adjust your plan if needed): "
                + ownerNotes.joined(separator: " | ")
        }
        messages.append(["role": "user", "content": [
            ["type": "text", "text": "Step \(step). Screenshot is \(Int(image.size.width))x\(Int(image.size.height)) px.\(note)"],
            ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + image.data.base64EncodedString()]],
        ]])

        let t0 = Date()
        let (reply, tier) = try await complete(messages: messages, config: config, navigationOnly: navigationOnly)
        let timing = String(format: "llm %.1fs%@", Date().timeIntervalSince(t0), tier == "fast" ? " fast" : "")
        messages.append(reply)
        return Decision(reply: reply, image: image, timing: timing, tier: tier)
    }

    /// Downscale so the model sees a small image; returns JPEG + its pixel size.
    static func shrink(_ data: Data) throws -> (data: Data, size: CGSize) {
        let fail = NSError(domain: "agent", code: 2, userInfo: [NSLocalizedDescriptionKey: "undecodable screenshot"])
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw fail }
        let scale = min(1, maxImageWidth / CGFloat(image.width), maxImageHeight / CGFloat(image.height))
        let size = CGSize(width: (CGFloat(image.width) * scale).rounded(),
                          height: (CGFloat(image.height) * scale).rounded())
        let out = NSMutableData()
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let destination = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { throw fail }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(origin: .zero, size: size))
        guard let small = context.makeImage() else { throw fail }
        CGImageDestinationAddImage(destination, small, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw fail }
        return (out as Data, size)
    }

    /// Old screenshots cost tokens and add nothing; keep only the latest few.
    static func dropOldImages(_ messages: inout [[String: Any]], keep: Int) {
        var seen = 0
        for i in messages.indices.reversed() {
            guard let parts = messages[i]["content"] as? [[String: Any]],
                  parts.contains(where: { $0["type"] as? String == "image_url" }) else { continue }
            seen += 1
            if seen > keep {
                messages[i]["content"] = parts.filter { $0["type"] as? String != "image_url" }
                    + [["type": "text", "text": "(older screenshot removed)"]]
            }
        }
    }

    /// One chat completion; returns the assistant message and the service tier that served it.
    static func complete(messages: [[String: Any]], config: LLMConfig, navigationOnly: Bool = false) async throws -> (reply: [String: Any], tier: String) {
        var request = URLRequest(url: config.chatURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        if !config.apiKey.isEmpty { request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization") }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [
            "model": config.model,
            "messages": messages,
            "tools": navigationOnly ? tools.filter {
                guard let function = $0["function"] as? [String: Any], let name = function["name"] as? String else { return false }
                return name == "open_app" || name == "wait"
            } : tools,
            "tool_choice": "auto",
            "max_tokens": 1024,
        ]
        // Faster, pricier serving where the model has it (e.g. Claude Opus 5); ignored elsewhere.
        if config.fastTier { body["service_tier"] = "fast" }

        // Optional reasoning effort. Automatic sends nothing (provider default); each provider
        // gets its own parameter dialect. Unsupported choices fall back to the default once.
        let effort = config.reasoningEffort
        let hardKey = "\(config.provider.rawValue):\(config.model)"
        let canApplyEffort = effort != .automatic && !reasoningUnsupported.contains(hardKey)
            && !(effort == .off && reasoningRequired.contains(config.model))
        if canApplyEffort {
            switch config.provider {
            case .deepSeek:
                if effort == .off {
                    body["thinking"] = ["type": "disabled"]
                    body["reasoning_effort"] = "none"
                } else {
                    body["thinking"] = ["type": "enabled"]
                    let mapped: String
                    switch effort {
                    case .low: mapped = "low"
                    case .max: mapped = "max"
                    default: mapped = "high" // DeepSeek maps medium -> high.
                    }
                    body["reasoning_effort"] = mapped
                }
            case .openRouter:
                let mapped: String
                switch effort {
                case .off: mapped = "none"
                case .low: mapped = "low"
                case .medium: mapped = "medium"
                case .high: mapped = "high"
                default: mapped = "max"
                }
                body["reasoning"] = ["effort": mapped]
            case .openAI:
                let mapped: String
                switch effort {
                case .off: mapped = "none"
                case .low: mapped = "low"
                case .medium: mapped = "medium"
                case .high: mapped = "high"
                case .max: mapped = "xhigh"
                default: mapped = "high"
                }
                body["reasoning_effort"] = mapped
            case .custom:
                let mapped: String
                switch effort {
                case .off: mapped = "none"
                case .low: mapped = "low"
                case .medium: mapped = "medium"
                default: mapped = "high"
                }
                body["reasoning_effort"] = mapped
            case .qwenRealtime:
                break
            }
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let message = ((json?["choices"] as? [[String: Any]])?.first?["message"]) as? [String: Any] else {
            let body = String(data: data, encoding: .utf8) ?? ""
            let lower = body.lowercased()
            if canApplyEffort && (response as? HTTPURLResponse)?.statusCode == 400
                && (lower.contains("reasoning") || lower.contains("thinking")) {
                // The model may refuse "private" thinking off, or may not understand the field
                // at all. Retry with the model default once; never fail a task over the knob.
                if effort == .off { reasoningRequired.insert(config.model) }
                reasoningUnsupported.insert(hardKey)
                return try await complete(messages: messages, config: config, navigationOnly: navigationOnly)
            }
            throw NSError(domain: "agent", code: (response as? HTTPURLResponse)?.statusCode ?? 0,
                          userInfo: [NSLocalizedDescriptionKey: String(body.prefix(400))])
        }
        // With a BYOK provider key OpenRouter's own cost is 0 and the provider's is in cost_details.
        let usage = json?["usage"] as? [String: Any]
        spent += (usage?["cost"] as? Double ?? 0)
            + ((usage?["cost_details"] as? [String: Any])?["upstream_inference_cost"] as? Double ?? 0)
        // Echo back only what the API accepts in history.
        var reply: [String: Any] = ["role": "assistant", "content": message["content"] as? String ?? ""]
        if let calls = message["tool_calls"] { reply["tool_calls"] = calls }
        // DeepSeek requires reasoning_content to be echoed on every tool-carrying turn.
        if let reasoning = message["reasoning_content"] { reply["reasoning_content"] = reasoning }
        // OpenRouter reports the fast tier as "priority".
        let tier = json?["service_tier"] as? String ?? "default"
        return (reply, tier == "default" ? "default" : "fast")
    }

    static let tools: [[String: Any]] = {
        func tool(_ name: String, _ description: String, _ props: [String: String], _ types: [String: String] = [:]) -> [String: Any] {
            [
                "type": "function",
                "function": [
                    "name": name,
                    "description": description,
                    "parameters": [
                        "type": "object",
                        "properties": props.reduce(into: [String: Any]()) { out, prop in
                            out[prop.key] = ["type": types[prop.key] ?? "number", "description": prop.value]
                        },
                        "required": Array(props.keys),
                    ] as [String: Any],
                ] as [String: Any],
            ]
        }
        return [
            tool("tap", "Tap a point.", ["x": "x pixel", "y": "y pixel"]),
            tool("long_press", "Touch and hold a point, e.g. for a context menu.", ["x": "x pixel", "y": "y pixel"]),
            tool("swipe", "Drag from (x1,y1) to (x2,y2); swipe up to scroll down.",
                 ["x1": "start x", "y1": "start y", "x2": "end x", "y2": "end y"]),
            tool("wait", "Wait for a loading screen, animation or keyboard to settle, then look again. "
                 + "Use 1-5 seconds; do not tap a loading screen repeatedly.",
                 ["seconds": "seconds, 1 to 5"]),
            tool("type", "Stage text for the SkyPilot keyboard (the preferred way to enter Chinese, emoji, or long text). "
                 + "Call type with the exact text, then tap the text field. If the SkyPilot keyboard is not shown, LONG-PRESS "
                 + "the globe/next-keyboard key (bottom-left), then choose 'SkyPilot 键盘' from the input-source menu. Then tap its "
                 + "orange '插入文字' button. Tap '切换键盘' on that keyboard if you need a normal keyboard afterwards.",
                 ["text": "text to enter"], ["text": "string"]),
            tool("paste", "Fallback only when the SkyPilot keyboard cannot be used: put text on the clipboard and send Cmd+V "
                 + "to the focused field. First tap the field, then call paste. If an Allow Paste dialog appears, tap Allow "
                 + "and continue; verify the result with a screenshot.",
                 ["text": "text to paste"], ["text": "string"]),
            tool("home", "Go to the home screen.", [:]),
            tool("open_app", "Launch an installed app by its name as shown on the home screen.",
                 ["name": "app name, e.g. Settings, Lyft"], ["name": "string"]),
            tool("ask_user_question", "Ask the phone's owner for missing information or a decision, then wait for the answer. "
                 + "This app comes to the front while waiting, so reopen the app you were using afterwards.",
                 ["question": "the question to show the user"], ["question": "string"]),
            tool("done", "Finish.", ["summary": "what happened"], ["summary": "string"]),
        ]
    }()
}
