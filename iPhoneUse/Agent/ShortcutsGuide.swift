//
//  ShortcutsGuide.swift
//  iPhoneUse
//
//  How to start runs from outside the app: the "Run Agent" App Intent (Shortcuts,
//  Siri, Action button) and the iphoneuse://run?prompt=... deep link.
//

import SwiftUI
import UIKit

enum DeepLink {
    static let example = "skydive://run?prompt=%E6%89%93%E5%BC%80%E8%AE%BE%E7%BD%AE%EF%BC%8C%E6%9F%A5%E7%9C%8B%E5%85%B3%E4%BA%8E%E6%9C%AC%E6%9C%BA%E4%BF%A1%E6%81%AF"

    /// The prompt of an `iphoneuse://run?prompt=...` link, nil for anything else.
    static func prompt(from url: URL) -> String? {
        guard ["skydive", "iphoneuse"].contains(url.scheme ?? ""), url.host() == "run",
              let prompt = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                  .queryItems?.first(where: { $0.name == "prompt" })?.value?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              !prompt.isEmpty
        else { return nil }
        return prompt
    }
}

struct ShortcutsGuideView: View {
    var body: some View {
        Form {
            Section {
                Step(1, "打开「快捷指令」App，点按 + 新建一个快捷指令。")
                Step(2, "添加「开始任务」操作（来自 SkyPilot）。")
                Step(3, "填写任务内容；也可以留空，每次运行时再询问。")
                Step(4, "用 Siri、操作按钮、轻点背面、小组件或自动化来运行它。")
                Link(destination: URL(string: "shortcuts://")!) {
                    Label("打开快捷指令", systemImage: "arrow.up.forward.app")
                }
            } header: {
                Text("快捷指令")
            } footer: {
                Text("也可以直接对 Siri 说「让 SkyPilot 开始任务」。")
            }

            Section {
                Text(DeepLink.example)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                Button("复制示例", systemImage: "doc.on.doc") { UIPasteboard.general.string = DeepLink.example }
            } header: {
                Text("Deep Link")
            } footer: {
                Text("打开这个链接会用其中的 prompt 新建任务。中文需要先做 URL 编码；在快捷指令中使用「打开 URL」操作。")
            }
        }
        .navigationTitle("快捷指令与 Deep Link")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct Step: View {
    let number: Int
    let text: String

    init(_ number: Int, _ text: String) {
        self.number = number
        self.text = text
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(.secondary)
            Text(text)
        }
    }
}
