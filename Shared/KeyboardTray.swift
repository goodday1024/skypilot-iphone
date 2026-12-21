import Foundation
import UIKit

/// A tiny text tray shared by the app and the SkyPilot keyboard extension through an App Group.
/// The keyboard calls `textDocumentProxy.insertText` so Unicode reaches any text field without
/// the system clipboard / "Allow Paste" prompt.
enum KeyboardTray {
    static let infoKey = "SkydiveAppGroup"
    static let fileName = "skydive-pending-text.txt"
    /// Custom pasteboard representation used only when the App Group container is unavailable.
    /// The keyboard reads it only after an explicit button tap.
    static let pasteboardType = "com.skydive.pending-text"

    static var appGroup: String {
        Bundle.main.object(forInfoDictionaryKey: infoKey) as? String ?? ""
    }

    static var containerURL: URL? {
        guard !appGroup.isEmpty else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
    }

    static var pendingURL: URL? {
        containerURL?.appendingPathComponent(fileName)
    }

    @discardableResult
    static func stage(_ text: String) -> Bool {
        guard let url = pendingURL else { return false }
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    static func clear() {
        if let url = pendingURL { try? FileManager.default.removeItem(at: url) }
    }

    static var pendingText: String? {
        guard let url = pendingURL, let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
        return text
    }

    /// Fallback staging for a keyboard whose App Group container is unavailable (for example a
    /// sideloaded build whose provisioning profile did not include the group entitlement).
    /// Keep the text under our own pasteboard type so the keyboard only inserts text the app
    /// staged, not whatever happened to be on the general clipboard.
    static func stageOnPasteboard(_ text: String) {
        let data = Data(text.utf8)
        let item: [String: Any] = [
            pasteboardType: data,
            "public.utf8-plain-text": text,
        ]
        UIPasteboard.general.items = [item]
    }

    static var pasteboardText: String? {
        guard let data = UIPasteboard.general.data(forPasteboardType: pasteboardType),
              let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
        return text
    }

    static func clearPasteboardFallback() {
        if UIPasteboard.general.types.contains(pasteboardType) {
            UIPasteboard.general.items = []
        }
    }
}
