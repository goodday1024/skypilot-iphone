import UIKit

/// A deliberately simple keyboard. It owns no letters: the agent stages text with the `type`
/// tool and this keyboard inserts that text through UITextDocumentProxy (the same route as a
/// normal keyboard), so no clipboard permission dialog is involved.
final class KeyboardViewController: UIInputViewController {
    private let titleLabel = UILabel()
    private let stateLabel = UILabel()
    private let previewLabel = UILabel()
    private let insertButton = UIButton(type: .system)
    private let returnButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)
    private let switchButton = UIButton(type: .system)
    private let warningLabel = UILabel()
    private var refreshTimer: Timer?
    private var currentText = ""
    private enum TrayMode { case group, clipboard, noAccess }
    private var trayMode: TrayMode?
    private var lastPasteboardChange = 0

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.secondarySystemBackground
        buildUI()
        reloadPending()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // Re-evaluate hasFullAccess and the container on every appearance: changing Full Access
        // in Settings must not keep the previous explanation on screen.
        trayMode = nil
        reloadPending()
        if refreshTimer == nil {
            refreshTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in self?.reloadPending() }
            }
            if let refreshTimer { RunLoop.main.add(refreshTimer, forMode: .common) }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    private func buildUI() {
        titleLabel.text = "SkyPilot 键盘"
        titleLabel.font = .systemFont(ofSize: 13, weight: .bold)
        titleLabel.textColor = .label

        switchButton.setTitle("切换键盘", for: .normal)
        switchButton.setImage(UIImage(systemName: "globe"), for: .normal)
        switchButton.tintColor = .secondaryLabel
        switchButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        switchButton.addTarget(self, action: #selector(openNextKeyboard), for: .touchUpInside)

        let top = UIStackView(arrangedSubviews: [titleLabel, UIView(), switchButton])
        top.axis = .horizontal
        top.alignment = .center
        top.spacing = 8

        stateLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        stateLabel.textColor = .secondaryLabel

        previewLabel.font = .systemFont(ofSize: 15, weight: .medium)
        previewLabel.textColor = .label
        previewLabel.numberOfLines = 4
        previewLabel.lineBreakMode = .byTruncatingTail

        insertButton.setTitle("插入文字", for: .normal)
        insertButton.titleLabel?.font = .systemFont(ofSize: 17, weight: .bold)
        insertButton.backgroundColor = .systemOrange
        insertButton.setTitleColor(.white, for: .normal)
        insertButton.layer.cornerRadius = 13
        insertButton.addTarget(self, action: #selector(insertPendingText), for: .touchUpInside)
        insertButton.heightAnchor.constraint(equalToConstant: 60).isActive = true

        returnButton.setTitle("换行 / 回车", for: .normal)
        returnButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        returnButton.setTitleColor(.secondaryLabel, for: .normal)
        returnButton.addTarget(self, action: #selector(insertReturn), for: .touchUpInside)

        deleteButton.setTitle("删除一字", for: .normal)
        deleteButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        deleteButton.setTitleColor(.secondaryLabel, for: .normal)
        deleteButton.addTarget(self, action: #selector(deleteBackward), for: .touchUpInside)
        let actionRow = UIStackView(arrangedSubviews: [deleteButton, returnButton])
        actionRow.axis = .horizontal
        actionRow.distribution = .fillEqually
        actionRow.spacing = 8

        warningLabel.font = .systemFont(ofSize: 11)
        warningLabel.textColor = .secondaryLabel
        warningLabel.numberOfLines = 3
        warningLabel.text = "先用 SkyPilot 的文字工具准备内容，再点「插入文字」。\n需要普通键盘时点右上角「切换键盘」。"

        let stack = UIStackView(arrangedSubviews: [top, stateLabel, previewLabel, insertButton, actionRow, warningLabel])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
            view.heightAnchor.constraint(equalToConstant: 330),
        ])
    }

    private func reloadPending() {
        // A missing App Group container says nothing about Full Access. Check the keyboard's
        // own hasFullAccess first: on an ad-hoc iPad build whose signature lacks the App Group
        // entitlement, Full Access is on but the shared container is still nil.
        let containerAvailable = KeyboardTray.containerURL != nil
        let mode: TrayMode = containerAvailable ? .group : (hasFullAccess ? .clipboard : .noAccess)

        if mode != trayMode {
            trayMode = mode
            currentText = ""
            switch mode {
            case .noAccess:
                stateLabel.text = "需要完全访问权限"
                previewLabel.text = "请到 设置 → 通用 → 键盘 → 键盘 → SkyPilot 键盘，打开「允许完全访问」。"
                insertButton.isEnabled = false
                insertButton.alpha = 0.45
            case .clipboard:
                lastPasteboardChange = UIPasteboard.general.changeCount
                stateLabel.text = "剪贴板备用模式"
                previewLabel.text = "完全访问已开启，但读不到 App Group 共享区。\n点「插入文字」会读取 SkyPilot 的 type 工具准备的内容。"
                insertButton.isEnabled = true
                insertButton.alpha = 1
            case .group:
                break
            }
        }
        guard mode == .group else {
            if mode == .clipboard, UIPasteboard.general.changeCount != lastPasteboardChange {
                // changeCount is readable without touching clipboard contents. A new type call
                // (or another copy) makes the button available again; the tap still verifies
                // that the item is our private SkyPilot type before inserting anything.
                lastPasteboardChange = UIPasteboard.general.changeCount
                stateLabel.text = "剪贴板备用模式"
                previewLabel.text = "完全访问已开启，但读不到 App Group 共享区。\n点「插入文字」会读取 SkyPilot 的 type 工具准备的内容。"
                insertButton.isEnabled = true
                insertButton.alpha = 1
            }
            return
        }

        let text = KeyboardTray.pendingText ?? ""
        guard text != currentText else { return }
        currentText = text
        if text.isEmpty {
            stateLabel.text = "暂无待插入文字"
            previewLabel.text = "让 SkyPilot 先调用 type 工具准备文字；这里会自动显示。"
            insertButton.isEnabled = false
            insertButton.alpha = 0.45
        } else {
            stateLabel.text = "准备插入 \(text.count) 个字"
            previewLabel.text = text
            insertButton.isEnabled = true
            insertButton.alpha = 1
        }
    }

    @objc private func insertPendingText() {
        if trayMode == .clipboard {
            guard hasFullAccess, let text = KeyboardTray.pasteboardText else {
                stateLabel.text = "没有待插入文字"
                previewLabel.text = "让 SkyPilot 先调用 type 工具准备文字，再点一次。"
                insertButton.isEnabled = false
                insertButton.alpha = 0.45
                lastPasteboardChange = UIPasteboard.general.changeCount
                return
            }
            // Clear our private representation before inserting. The read happens only here,
            // in direct response to the owner's tap, as iOS requires for pasteboard access.
            KeyboardTray.clearPasteboardFallback()
            lastPasteboardChange = UIPasteboard.general.changeCount
            textDocumentProxy.insertText(text)
            currentText = ""
            stateLabel.text = "已插入 ✓"
            previewLabel.text = "文字已进入输入框；需要普通键盘请点右上角切换。"
            insertButton.isEnabled = false
            insertButton.alpha = 0.45
            return
        }

        let text = KeyboardTray.pendingText ?? ""
        guard !text.isEmpty else { return }
        KeyboardTray.clear()
        textDocumentProxy.insertText(text)
        currentText = ""
        stateLabel.text = "已插入 ✓"
        previewLabel.text = "文字已进入输入框；需要普通键盘请点右上角切换。"
        insertButton.isEnabled = false
        insertButton.alpha = 0.45
    }

    @objc private func insertReturn() {
        textDocumentProxy.insertText("\n")
    }

    @objc private func deleteBackward() {
        textDocumentProxy.deleteBackward()
    }

    @objc private func openNextKeyboard() {
        advanceToNextInputMode()
    }
}
