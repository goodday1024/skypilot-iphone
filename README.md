# SkyPilot · iPhone / iPad 真机版

[![License: AGPL v3](https://img.shields.io/badge/License-AGPL_v3-blue.svg)](LICENSE) · [github.com/goodday1024/skypilot-iphone](https://github.com/goodday1024/skypilot-iphone)

一个全部在 iPhone / iPad 上运行的开源「AI 操作手机」实验：界面模仿 Codex 的克制黑白风格，语音或打字说一句，SkyPilot 就看着最新屏幕，在你自己的 iPhone 上点按、滑动、输入和切换 App；你可以在它工作时随时补充要求，它会用最新画面重新判断。

> 非 OpenAI 官方作品，与 OpenAI 无关联。产品交互概念受 [OpenAI Skydive](https://openai.com/index/meet-skydive/) 启发；设备控制底座来自 [EliotAndres/iphone-use-app](https://github.com/EliotAndres/iphone-use-app)（AGPL-3.0），详见 [NOTICE.md](NOTICE.md)。

![SkyPilot 首页](docs/screenshots/home-light.png)

## 验证记录

测试设备：**iPhone 15 Pro Max，iOS 27.3（24C5037i）**，开发者模式已开；Xcode 27.2。

- 使用带 Network Extension 权限的 ad-hoc profile 手动签名安装，**App 在真机上启动并完成渲染**。
- **内置回环 VPN 真机启动成功**，状态栏出现 VPN 标识；`LoopbackVPN.start()` 返回成功。
- 在 App 容器里放入自己的 `pairingFile.plist` 后，连接状态变为「已连接，可以开始」；设置页显示 **只差 1 步：模型 API Key**。
- 通过真机 `-agentScript`（不走 LLM 的确定性脚本）完成：读取当前屏幕 → 打开「备忘录」→ 等待 → 截图 → 返回主屏幕。截图与日志已从设备容器拉回检查，**真实操控链路跑通**。
- 真机实测了 **剪贴板粘贴**：`paste` 先把文字放到 `UIPasteboard`，再用 CoreDevice HID 发送 **⌘V**；iOS 会弹「允许粘贴」。在备忘录里允许后能插入文字，但在淘宝搜索页发现「允许粘贴」的同一次点按会穿透到下层「语音搜索」，粘贴结果不稳定。因此新增了 **SkyPilot 键盘扩展**（用 `UITextDocumentProxy.insertText` 原生输入，正常走 App Group 时不经过剪贴板和系统弹窗；签名缺 App Group 时有剪贴板备用模式）；扩展已构建并随 App 安装，启用步骤见「输入文字」一节。
- 真机 UI 截图与 3 个模拟器 XCUITest（演示任务全流程；侧栏/设置/模型与语音服务商切换；阿里云百炼 Qwen 实时语音设置）通过。
- 品牌 Logo 的光标改为无尾巴的圆角三角箭头（3 个角都圆角），`SkydiveMark` 与 App Icon 同步更新；底纹沿用原来的六瓣蓝白花朵。

**需要自备 API Key 的验证**：模型云端调用（DeepSeek）、真实麦克风录音 + Qwen 实时转写已在测试机上由机主实际使用；本仓库不包含任何 API Key。其他模型/语音服务商未逐一验证。

### 关于「全部在 iPhone 上」

运行期**不需要 Mac**：App 启动内置回环 VPN → 连接这台 iPhone 自己的开发者服务 → 模型在手机上运行 Agent 循环 → 截图只发送给你选择的服务商。第一次安装时需要 Mac/Xcode 签名，这无法避免；安装后可以拔掉连接。

### 直接在「设置」里配对（iOS 27+，无需 Mac）

iOS 27 起，系统设置里的 **设置 → 隐私与安全性 → 开发者模式** 会列出同一局域网内广播 `_remotepairing-pairable-host._tcp` 的主机，显示为「Pair with SkyPilot」。这正是不需要电脑的机内配对。实现位于 `iPhoneUse/Device/OnDevicePairingManager.swift` 和 `iPhoneUse/Settings/OnDevicePairingView.swift`：

- App → 设置 →「本机配对（iOS 27）」→ 开始配对。App 用 `pairable_host_prepare` 生成全新 host 身份和 TXT 记录，在本地打开 TCP 端口，用系统 `NetService` 广播（没有自建组播，无需 multicast entitlement）。
- 用户到 **设置 → 隐私与安全性 → 开发者模式 → 配对 → SkyPilot**，系统会连接到 App；设备要求配对码时，App 通过**本地通知**显示 6 位数字（通知权限首次会询问），同时在 App 页面显示大号配对码。
- 设备连入后 `pairable_host_accept_fd` 完成反转角色的 RPPairing pair-setup；成功后 `rp_pairing_file_write` 生成 pairing 文件并同时写入 App 的 `Documents/pairingFile.plist` 和 Application Support，随后尝试用新文件连接。
- 一次输错配对码或连接中断时，设置界面会在同一主机上重试：App 保留同一 host identity，继续广播并监听，只在新配对码回来后重新弹出通知；只有成功、用户取消或广播失败才收回服务。（配对过程中的失败原因会写到 `Library/Caches/ondevice-pairing.log`，不含配对码。）
- 需要 Wi‑Fi，并在首次弹窗允许「本地网络」和通知权限。每次开始都会生成新的 host 身份（旧配对文件仍保留，失败不会覆盖）。

> 早期的做法（用 `tunnel_create_rppairing` 从 App 通过回环 VPN 主动向自己发起旧式 pair-setup）在 iOS 27.3 被系统重置 connection，已删除，不再使用。现在依赖的是 iOS 27 新增的系统发起型配对流程。
>
> 该入口的代码和编译已通过，但还需要在真机上完成一次配对验证；若没有成功，仍可走下面的配对文件导入。

### iPad 适配

- 工程现在声明为 Universal（`TARGETED_DEVICE_FAMILY = 1,2`），iPad 支持竖屏、横屏、上下颠倒横屏；iPhone 仍只支持竖屏。
- iPad 常规宽度（全屏或较宽的 Split View）下，侧边栏常驻左侧；主内容栏最宽 820pt 居中，设置页内容最宽 760pt 居中，避免横屏拉伸成整行。
- 任务页的实时画面框和每步缩略图会按实际截图的宽高比显示：iPad 横屏/竖屏为宽扁或较高的平板框，iPhone 仍为竖屏框，不再把所有截图裁进 9:19.5 的 iPhone 框。
- **触控坐标：** iPad 截图是界面正立坐标，而 HID 触摸面板的 0..65535 坐标在“竖持设备”的物理帧中。每次触控前通过 CoreDevice `deviceinfo.getdisplayinfo` 读取 `currentOrientation` / `nativeOrientation`，把截图坐标逆旋转到面板坐标（`touchTurn`，iPhone 为 0）。这台 iPad 实测显示信息为 `rot0,rot270`，即横屏时需要转 90°，之前直接发送截图坐标是点不中的主因。
- **模型截图清晰度：** 视觉输入的缩放不再固定 450 宽，而是长边上限 1000、宽度上限 900；iPad 横屏约 900×620（之前 450×310），坐标更准，iPhone 仍约 460×1000。
- iPad 窄窗口或 iPhone 仍然使用原来的抽屉侧栏 + 满宽内容。`sdDeviceName` 会把「你的 iPhone…」「此 iPhone 的连接」「iPhone 工作区」等文案在 iPad 上换成 iPad。
- 已在 **iPad Pro 13-inch (M5) Simulator（iPadOS 26.5）** 上截图验证首页、任务页和设置页，并重跑 3 个 iPhone 模拟器 XCUITest（通过）。用户实体 iPad（iPadOS 27.0.1）的配对与安装尚未验证（现有 iPhone 签名 profile 的 ProvisionedDevices 不包含 iPad UDID）。

![iPad 首页](docs/screenshots/ipad-home.png)

### 配对文件（旧系统 / 手动导入）

- iOS 27+ 优先用上面的「本机配对」，不需要 Mac，也不需要预先的 pairing 文件。
- iOS 26 或准备离线导入：需要一台 Mac 生成一次 RP pairing 文件（`idevice-tools rppairing pair my-mac pairingFile.plist`，或 iLoader/StikDebug 已有的文件），再用 App 内「配对文件 → 从文件导入」。导入的 pairing 文件不要分享给别人。

## 核心体验

| | |
|---|---|
| ![首页（浅色）](docs/screenshots/home-light.png) | ![首页（深色）](docs/screenshots/home-dark.png) |
| 首页：任务流与输入卡 | 深色外观 |
| ![任务进行中](docs/screenshots/task-running-dark.png) | ![任务完成](docs/screenshots/task-done-dark.png) |
| 任务进行中：最新屏幕与步骤 | 任务完成：结果摘要 |
| ![设置](docs/screenshots/settings-dark.png) | ![iPad 首页](docs/screenshots/ipad-home.png) |
| 设置：模型、语音、待命与外观 | iPad 常驻侧栏 |

更多图片见 [`docs/screenshots/`](docs/screenshots/)。

### 实时观察屏幕 + 随时改需求

- 每次决策前都取 **LiveScreen 的最新 HEVC 解码帧**（而不是 0.9 秒前的旧 PNG）；模型看到的是动作发生后的新画面。
- 普通情况下每一步：最新截图 → 模型工具调用 → 执行点击/滑动/输入/开 App → 下一步再看最新画面。
- **边说边做**适用于百炼 Qwen 实时语音。进入 **设置 → 语音输入**，选择阿里云百炼，填好 Key，开启「持续语音监听」和「边说边做」（默认开启）。回首页开启「待命」，或者在任务进行中直接说话。输入框的麦克风仍用于录制可编辑的草稿。
  - 试着连贯地说「打开备忘录，然后找一下我昨天写的购物清单」。听清「打开备忘录」时就可以启动应用。你继续说，整句话会作为同一个任务处理。若你中途改口，未执行的旧决定会作废。已经打开的应用不会自动切回。
  - 听到说话后，待命模式在本机启动实时画面和解码，不等整句转写才开始。空闲待命时不开画面流。退出、识别失败、超时和任务结束时释放这次画面。执行过程中麦克风仍能接收改口。
  - 每句话最多提前执行一次打开应用或回主屏幕。试试「我想打开微信」「帮我把微信打开」「帮我在微信里找小李」。手机在待命时预读已安装的应用，缓存只在内存中保存，任务结束时若已过 90 秒就刷新。若同时安装了微信和微信读书，会等名称明确或整句话结束再匹配。单独的打开指令不调用视觉模型。
  - 「点一下搜索」「点击通讯录」等明确指令会先用本机 Vision 识别搜索、通讯录、首页、发现、设置这几个文字。等说完后，只有单一、高置信度且画面未变的匹配才能在本机点按，仍可能把普通文字误识为按钮。单次「往下翻一页」「向上滑」也可在整句后本机执行。
  - 部分看屏指令（如「点一下朋友圈」）会在说话时把已确认的文字和当前帧发给对话模型，可能产生额外费用。最终指令和画面都一致才会复用判断。文本修订、画面变化、打断或中止会使旧提案失效。点按、滑动、输入和回答确认问题都等到整句。关掉「边说边做」可以只用整句转写。
  - **可选的音视频同传** 在百炼的推荐模型中选择 `qwen3.5-omni-flash-realtime`，打开「Omni 同步看屏」，重新进入待命。仅在百炼原生端点、待命且检测到说话时，向同一条语音 WebSocket 追加 JPEG 画面，每秒至多一帧，包含屏幕上可见的隐私信息。开关默认关闭，重启或换模型后关闭。百炼可能另收图像和生成费用，应用内费用计数未覆盖这些费用。原有 Qwen-Audio Plus 和 Flash 不会通过语音通道发送图片。
  - 可试「点右上角的搜索图标」。Omni 根据当前语音和画面返回导航位置，与普通视觉判断并行。仅限上述五种导航目标的单一明确口令。关联本轮语音、核对完整指令、位置范围和最新画面后，最多执行一次。Omni 不会直接输入、付款或发送。若未得到合适的候选或网络过慢，仍走原来的对话模型。该模式属于实验功能，尚未验证真机延迟或模型定位准确度。
  - 「设置 → 语音输入 → 上次语音」标明最后一次成功指令走的是哪条路径。本机用声音强度估算起点，可能受噪声影响。服务端说话开始事件、首段确认文字、整句、视觉请求、首次发出操作与设备返回分别计时，部分阶段重叠，不应直接相加。操作返回不代表应用已经完成渲染。
  - 执行点按或打开应用后，SkyPilot 会检查新画面是否趋于稳定。如果没有可用的新帧，就重新获取截图。模型明确要求等待的时长仍会保留。
  - 实时通道按 Qwen 的 `item_id` 合并多次增量，`text` 用于提前导航，`stash` 用于预览和拦截改口，不会单独触发操作。最终使用 `completed.transcript`。只处理用户的输入语音，忽略模型的语音回复。其他转写服务商仍使用本地断句和文件上传。
- 普通任务结束或停止后关闭麦克风，待命模式保持到退出。普通首页空闲时不会监听。任务中补充的指令会通过 `steerEpoch` 中断旧请求，在新画面上继续判断。
- 每一步截图都会保存到 `Documents/shots/`，在任务时间线里可点开看；轨迹也打上 tap/swipe 的触点标记。
- **LiveScreen 帧超过 3 秒没有更新时，`agentScreenshot` 会改取一次 CoreDevice 的新 PNG 截图**，随后自动重启 LiveScreen，避免模型盯着冻结旧帧、反复用 `open_app` 测手机。若 CoreDevice 截图本身报 `BrokenPipe/channel closed`，`captureScreenshot` 会重试 3 次：停止屏幕流 → 重建 tunnel（必要时 `Connection.connect(force:)`）→ 重启 LiveScreen 再截图，不再一报错就结束任务。

### 待命模式

首页的「待命」卡片可以开启/结束一个**回到主屏幕、持续听你说话**的模式：

- **开启**：先检查模型与语音配置，再启动麦克风并自动回到 iPhone/iPad 主屏幕。空闲时不发任何模型请求、不点屏幕。
- **发令**：你在主屏幕直接说一句要求，空闲的待命模式会把这句话提交为一次普通任务（记录在任务历史里）。任务进行中再说的话，沿用实时监听作为 **steer** 插入，模型会带着最新截图重新判断，所以可以随时改需求。
- **任务结束后**：继续留在主屏幕之外的原 App / 原屏幕，麦克风不关，继续等待下一句；任务 `done` 不会像普通模式那样把 SkyPilot 拉回前台（`ask_user_question` 仍会回到 App 显示问题）。
- **退出**：说「结束本次任务」「结束待命」「退出待命」「停止监听」等，或回到 App 点「结束待命」；会取消当前任务并关闭麦克风。普通任务里的停止按钮只停止当前任务，待命模式会继续等待下一句。整句只是「结束」「结束吧」也会被识别为退出。
- 待命开启前必须在语音设置里配置好转写服务商和 Key，并开启「持续语音监听」；缺少设置会在待命卡片上提示原因。待命状态只在 App 运行期间有效（后台音频保持它运行）；如果 App 被系统杀掉，需要重新开启。

### Agent 系统提示词

默认提示词是一份精炼的 iPhone 操作手册（约 4,000 字符；过长会分散模型注意力，实测会变差）（可在 设置 → 自定义指令 查看/修改；未自定义时使用内置版本）。它覆盖：

- 每一步先写一句简短推理、只调用一个工具；坐标按最新截图、要点在可见控件的中心；
- 安全边界：发消息、付款、删除、改账号/权限等不可逆操作前必须 `ask_user_question` 确认；购物停在支付确认页，绝不点付款/刷脸；不绕过密码、验证码、反爬或权限弹窗；
- 弹窗、权限框、广告、更新提示、通知横幅、分享面板、加载中、白屏、键盘遮挡、系统设置、控制中心、App 切换器、锁屏/验证码、选择器滚轮、搜索/浏览器等情况的处理方式；
- 导航：优先 `open_app`，使用 App 内的返回/关闭按钮，滚动方向，避免顶部边缘/底部 Home 条误触；误入 SkyPilot 时用 `open_app` 回到目标 App；
- **输入法**：先点输入框，再 `type(text=…)` 预备文字，**长按**左下角地球/切换键盘键，在弹出的输入法菜单里选 **SkyPilot 键盘**，点橙色「插入文字」并确认出现「已插入 ✓」；新键盘有「删除一字」「换行 / 回车」「切换键盘」；正常键盘才用于退格、空格、搜索；切不到 SkyPilot 键盘才退回 `paste`（剪贴板+⌘V，遇到「允许粘贴」要点允许，弹出语音搜索等面板要关掉重来）；
- **键盘不弹出时**：先确认点的是可编辑输入区，而不是标签/搜索建议/麦克风或相机图标 → `wait(1)` → 仍无键盘再点一次（不要连点）→ 遇到编辑菜单/语音面板先关掉 → 滚动或关闭弹层、确认页面可编辑 → 返回上一页重进，或 `home → open_app` 同一 App 一次 → 最后才 `ask_user_question`。`type()` 只预备文字、不会开键盘，`paste` 也要求输入框有焦点；
- 失败恢复：同一操作两次无变化就换策略，不重复瞎点；加载时可用新增的 `wait(seconds=1…5)` 工具等待再截图；
- `done` 的总结必须真实：做了什么、停在哪里、还缺什么。

该提示词在每次运行开始时读取；若你在「自定义指令」里保存过自己的版本，需要手动把新规则合并进去（或恢复默认提示词）。

### 模型服务商（内置、可切换、各存各的 Key）

默认服务商是 **DeepSeek**（OpenAI 兼容 Chat Completions 工具调用 + 图像输入）：

| 服务商 | Base URL | 默认模型 | 备注 |
|---|---|---|---|
| DeepSeek | `https://api.deepseek.com` | `deepseek-flash` | 还有 `deepseek-v4-pro`；需要支持图像输入和工具调用的模型 |
| OpenAI（ChatGPT） | `https://api.openai.com/v1` | `gpt-5.4` | **ChatGPT 订阅不等同于 API 用量**，请到 platform.openai.com 创建 API Key；请选支持 Chat Completions 图像输入 + 工具调用的模型（如 gpt-5.4） |
| OpenRouter | `https://openrouter.ai/api/v1` | `anthropic/claude-haiku-5.5` | 可用 Haiku / Sonnet 等；一个 Key 覆盖很多模型 |
| 自定义 | 用户填写 | 用户填写 | 任何 OpenAI 兼容 `/chat/completions` |

- 「测试连接」：OpenRouter 用 `/key`，其余用 `/models`；模型选择器支持自定义模型 ID 和读取 `/models`。
- 每个服务商的 API Key 存在 **本机 Keychain**（`com.skydive.iphone`），切换服务商会加载各自上次保存的 Key 和模型。
- **思考强度**：设置 → 模型 API Key →「思考强度」，可选 自动 / 关闭 / 低 / 中 / 高 / 最高。自动不发送任何参数；OpenAI/自定义用 `reasoning_effort`，OpenRouter 用 `reasoning.effort`，DeepSeek 用 `reasoning_effort` + `thinking`。DeepSeek 思考模式会把 `reasoning_content` 一并回传到历史消息；不支持的模型会退回默认并记住。
- 模型能力说明：GPT-6.1 Terra 在 Chat Completions 下的工具调用需要走 Responses API，不适用于本项目的单步 Chat Completions 工具循环，所以默认用 **gpt-5.4**；截至 2026-12 的官方文档显示它支持 Chat Completions、图像输入和 function calling。服务商更新很快，模型不可用时切到同服务商另一个支持视觉工具调用的模型即可。

### 语音输入（服务商独立可选）

语音转写不再写死 OpenRouter，设置 → 语音输入里有「转写服务商」选择：

- **跟随对话**：复用当前对话服务商、Base URL 和 Key；
- **阿里云百炼**：`qwen-audio-3.1-realtime-flash` / `qwen-audio-3.1-realtime-plus` / 3.0 系列，走 WebSocket 实时流式转写：`wss://dashscope.aliyuncs.com/api-ws/v1/realtime?model=…`。填百炼 API Key 即可；服务端 VAD 自动断句（连接时开启「边说边做」为 400 ms，关闭时为 650 ms，前者在短暂停顿时更容易分句），输入音频格式 PCM 16 kHz / 16-bit / mono。旧版本里用「自定义 + qwen-audio…realtime… 模型」填过的配置会自动迁移为这个内置服务商（并搬移 Keychain 里的 Key）。
- **OpenRouter**：`/audio/transcriptions` 的 `input_audio` JSON 格式；
- **OpenAI**：标准 multipart/form-data（`gpt-4o-mini-transcribe`、`gpt-4o-transcribe`、`whisper-1`）；
- **自定义**：兼容 `/audio/transcriptions` 的任意服务（OpenAI 风格 multipart），可填 Base URL / API Key / 模型。

说明：

- 各服务商的 Key 同样在 Keychain 中按服务商保存；切换转写服务商会自动带出合适的默认模型，仍可手动改模型 ID 和识别语言。
- **DeepSeek 目前没有公开的语音转写接口**，所以语音服务商候选里不含它；选阿里云百炼 / OpenRouter / OpenAI / 自定义即可。
- 持续监听默认开。第一次开始任务或待命会申请麦克风权限；iOS 显示橙点表示正在使用麦克风。来电或其他 App 抢占录音时会被系统打断，结束后自动恢复并在语音页显示原因。
- 手动录制 Qwen 草稿时会边录边向百炼发送音频，按下停止时提交一次。若 1.2 秒内没有转写再用 `response.create` 触发，收到完整转写后立即填入草稿。手动录音不会自动操控手机。
- 录音只发送给所选的转写服务，不经 SkyPilot 服务器。
- 真机权限提示：第一次开始任务（持续监听）、开启待命或手动录音会请求麦克风权限；使用的是远端转写 API，不申请系统「语音识别」权限。
- 排障：如果实时语音完全没有反应、系统也没有橙色麦克风标志，先确认没有在共享屏幕（屏幕共享/录屏）或通话占用麦克风；这种情况下 App 收到的原始音频会是全 0。排障可看 App 的 `Documents/agent-trace.log`（Debug 构建或启动参数 `-skydiveTrace YES` 才会写）。

### 输入文字：SkyPilot 键盘（主路径）+ 剪贴板 ⌘V（备用）

CoreDevice 的 HID 逐键输入只支持 US ASCII，中文走不通；剪贴板 → ⌘V 则被 iOS 的「允许粘贴」弹层卡住，实测在淘宝搜索页还会与下层控件抢触摸。现在主路径改成一个**不带字母的 SkyPilot 键盘扩展**：

1. 打开 App 一次，让系统登记新键盘；
2. 系统设置 → 通用 → 键盘 → 键盘 → 添加新键盘 → **SkyPilot 键盘**；
3. 点进 SkyPilot 键盘，打开 **允许完全访问**（键盘通过 App Group 读取 App 放进来的文字；不开完全访问读不到）；
4. 对模型说任务。模型输入文字时：
   - 调 `type(text=…)`：主 App 把文字写进 App Group 的文字托盘（文件 `skydive-pending-text.txt`）；
   - 点目标文本框；如果当前不是 SkyPilot 键盘，就**长按**键盘左下角的地球/切换键盘键，在输入法菜单里选 **“SkyPilot 键盘”**（上面有橙色「插入文字」按钮）；
   - 点「插入文字」：扩展调用 `textDocumentProxy.insertText(text)`，文字原生进入当前输入框，**不弹允许粘贴、不依赖输入法**；需要普通键盘时点右上角「切换键盘」。键盘还提供「换行 / 回车」键。

模型工具默认先用 `type`（键盘）。如果 SkyPilot 键盘尚未启用，才退回 `paste`：把文字写入剪贴板并用 `probe_paste` (Rust HID GUI+V) 发送 **⌘V**，这时仍可能出现系统的「允许粘贴」。`type` 这个工具名已从旧的 ASCII 逐键含义改成“为 SkyPilot 键盘预备文字”。

键盘文件在 `SkydiveKeyboard/`；共享托盘在 `Shared/KeyboardTray.swift`。App、TunnelProvider、SkydiveKeyboard 都用同一份 profile 手动签名（App Group `com.apple.security.application-groups` 已加入 entitlements）。签名时需要从 profile 为这些 target 配置同一个 App Group 的 entitlement。此键盘使用“无字母 + 插入文字”的极简布局，目的是把任何 Unicode 文本可靠地注入当前输入框。

**完全访问 ≠ App Group 可用。** 键盘是否真的开了完全访问现在用 `UIInputViewController.hasFullAccess` 判断；之前把 `FileManager.containerURL(forSecurityApplicationGroupIdentifier:) == nil` 当成“未开完全访问”，所以在 iPad 这类签名没有 App Group entitlement 的安装上会误报。现在若完全访问已开但读不到共享容器，键盘显示「剪贴板备用模式」：`type` 会把文字放进 SkyPilot 自有的 `UIPasteboard` 类型（`com.skydive.pending-text`），点「插入文字」时键盘扩展才读取并 `textDocumentProxy.insertText`（首次可能仍要允许粘贴）。要恢复无剪贴板的托盘模式，重签时主 App 和 SkydiveKeyboard 必须同时带有 App Group `group.com.skydive.iphone`（或修改 Info 的 `SkydiveAppGroup` 与 entitlements 为同一个 group）。iPad 上实测 `devicectl device info files --domain-type appGroupDataContainer --domain-identifier group.com.skydive.iphone` 返回 ContainerLookupErrorDomain 7，说明当时的签名没有这个共享容器。

### 开发者镜像（DDI）下载

你反馈的「下载开发者镜像总是 bad URL」，在设置的连接错误里能看到完整形态：`bad URL · Target: 10.7.0.1:49152 (Bonjour)`，失败点发生在 DDI 文件下载。

已做的修复：

- `DeveloperDiskImageService` 现在按顺序尝试多个镜像：
  1. `fastly.jsdelivr.net/gh/doronz88/DeveloperDiskImage@main/...`
  2. `cdn.jsdelivr.net/gh/doronz88/DeveloperDiskImage@main/...`
  3. `raw.githubusercontent.com/.../refs/heads/main/...`（直连，避开 GitHub 302）
  4. `github.com/.../raw/main/...`
  5. `ghproxy.net/https://raw.githubusercontent.com/...`
- 下载请求 90 秒超时；错误提示中文化；`BuildManifest.plist` 这种小文件成功后，`Image.dmg` 等大文件仍会逐个尝试镜像。
- **当前这台 iPhone**：为了立刻解除阻塞，我已通过 `devicectl` 把完整的 Cryptex DDI（BuildManifest / Image.dmg / trustcache / cryptex_info / root_hash / MountMethod）放进 App 容器的 `Documents/DDI`，现在 App 连接不再需要重新下载。新的下载代码已同时进入构建；换设备或清数据后仍可重下。
- 你提到的「开加速器就能下载」也符合现象：这是网络可达性问题而不是 URL 拼写错误；多镜像方案在不用加速器时也更有机会成功。

## 架构

```
iPhone（同一台设备）
┌──────────────────────────────────────────────┐
│  SwiftUI App：首页 / 任务页 / 设置            │
│    ├─ 语音：VoiceRecorder → 所选转写服务商    │
│    ├─ Agent：PhoneAgent.decideWhileListening  │
│    │     └─ Decide：截图 + 工具调用 ↔ 视觉模型 │
│    ├─ 屏幕：LiveScreen（HEVC 实时帧解码）      │
│    └─ 控制：DeviceSession → idevice FFI       │
│           ↕ 10.7.0.1（回环，不上外网）        │
│  TunnelProvider.appex：回环 VPN 数据包反射     │
│  Developer services（本机 CoreDevice）         │
└──────────────────────────────────────────────┘
```

- 无 Mac 桥接、无第二台手机、无外部硬件；除模型/语音请求外全部在本机完成。
- 长任务保持存活：开着后台监听时由麦克风音频会话延续；监听关闭/未配置时退回静音音频；同时请求后台定位。锁屏 Live Activity 显示当前步骤并允许停止（测试构建为单 profile 省略了 Widget，Xcode 正常签名时包含）。
- 停止按钮取消任务并唤醒等待中的提问；主屏幕的「实时观察中」状态可回到运行中的任务。

## 运行与构建

要求：macOS + Xcode（项目按 Xcode 27.2 测试），iPhone / iPad iOS 26+，Developer Mode 打开；内置 VPN 需要签名团队拥有 `Network Extension`（`packet-tunnel-provider`）权限。免费个人团队可用 `BUILTIN_VPN=NO` + 外部 LocalDevVPN 回退，但那不是本项目的默认路径。

```bash
# 1) idevice FFI（静态库很大，不提交仓库；先构建 device 与 simulator 版本）
scripts/build-idevice.sh sim
scripts/build-idevice.sh

# 2) 模拟器 Debug 构建（UI 开发/测试用）
xcodebuild -project Skydive.xcodeproj -scheme Skydive -configuration Debug \
  -destination 'platform=iOS Simulator,id=<SIM_UDID>' -derivedDataPath .build/DerivedData \
  CODE_SIGNING_ALLOWED=NO LIBRARY_SEARCH_PATHS='$(PROJECT_DIR)/iPhoneUse/idevice/sim' build
```

正常真机签名：在 Xcode 打开 `Skydive.xcodeproj`，给三个 target 选你的 Team，把 `BASE_BUNDLE_ID` 改成你自己的反域名（默认 `com.skydive.iphone`；扩展会自动使用 `.TunnelProvider` / `.AgentWidget`），然后选择你的 iPhone 运行。若你是付费团队，保持 `BUILTIN_VPN=YES`。

若没有登录 Xcode 账号，但已有带 Network Extension 权限的 distribution/ad-hoc profile，也可以在命令行无签名构建后手动重签主 App、`TunnelProvider.appex`、`SkydiveKeyboard.appex`（并按需移除 `AgentWidget.appex`），再通过 `devicectl` 安装。签名时要从 profile 读取 App Group，并为扩展设置对应的 entitlements。

免费个人团队不支持 Network Extension，可以将构建变量 `BUILTIN_VPN=NO` 并配合外部 LocalDevVPN 使用。

### Pairing file 获取（只做一次）

可选路径：

- iOS 27+：直接用 App 的「本机配对（iOS 27）」入口，走系统设置里的 Pair with SkyPilot 流程。
- iOS 26 或导入已有文件：使用 Mac 一次（`rppairing pair <host> <outfile>`，或 iLoader/StikDebug 的 `pairingFile.plist`），然后打开 App 设置 →「配对文件」从「文件」导入。

## 构建产物

本仓库不提交 `.ipa`、`.build`、签名资料、API Key、pairing 文件或实机录屏。可自行从源码构建未签名 IPA；安装时主 App 和 `PlugIns` 下的 AgentWidget / SkydiveKeyboard / TunnelProvider 都需要一起签，TunnelProvider 的 profile 要有 Network Extension 权限。

## 测试与复现

- 流式语音回归测试只需 Swift 和 Foundation，在仓库根目录运行 `swiftc iPhoneUse/Agent/StreamingSpeech.swift Tests/StreamingSpeechTests.swift -o /tmp/sky-speech-tests && /tmp/sky-speech-tests`。覆盖增量替换、乱序、重复、取消、超时、应用匹配和工具限制。
- 真机验证「边说边做」时，连续说「打开设置，然后看看通用里的本机信息」。观察说完前是否已打开设置，任务里应只有一条完整用户指令。再试试中途说「不对，先别点了」。这项新增功能尚未完成真机时延验证。
- 模拟器 UI 测试源码位于 [`UITests/`](UITests/)；测试辅助工程需要用 xcodegen 生成。
- 真机控制脚本（无需 LLM）：用 `xcrun devicectl device process launch ... -- -agentScript 'wait 1; shot a; open com.apple.mobilenotes; wait 2; shot b; home'` 启动，日志和截图写到 App 的 `Documents/`。
- 真机粘贴脚本：`-agentScript 'open com.apple.mobilenotes; wait 2; tap 0.9 0.958; wait 2; paste 你好…'`（先用 `-disableBackgroundListening YES` 避免脚本期间启用监听）——系统会弹「允许粘贴」，允许后文字进入文本框。
- 后台监听/Qwen 实时链路已在这台 iPhone 上用机主的百炼 Key 实际跑通；2026-12-20 机主确认「待命」和实时改需求可用。问题来自当时开启的共享屏幕占用了麦克风；关闭共享屏幕后正常。开发环境没有该 Key，不能独立重放；若报错，语音设置页会显示服务器或握手错误文字。
- 真机与模拟器截图见 [`docs/screenshots/`](docs/screenshots/)；演示模式是内置的模拟演示数据，不是真实模型调用。

## 目录

```
iPhoneUse/Agent/       首页、任务页、输入卡、语音、Agent 循环、模型/语音设置
iPhoneUse/Device/      回环 VPN、CoreDevice 会话、DDI、实时屏幕
iPhoneUse/Settings/    Codex 风格设置界面、模型/语音配置
TunnelProvider/        内置回环 Packet Tunnel Provider
SkydiveKeyboard/       SkyPilot 键盘（通过 App Group 文字托盘 + UITextDocumentProxy 注入）
AgentWidget/           Live Activity 小组件（正常签名构建包含）
Shared/                活动 AppIntent 共享代码
UITests/               模拟器 UI 测试源码
scripts/               idevice 静态库构建与宣传片脚本
docs/screenshots/      README 截图
```

## 已知限制

- **iOS 27+ 可直接在设置里配对**（设置 → 隐私与安全性 → 开发者模式 → Pair with SkyPilot）；未验证前仍可退回导入 pairing 文件。iOS 26 及以下必须一次性从 Mac 导入 pairing 文件。
- **后台监听默认开启**：普通任务运行时持续监听、任务结束或停止即关闭；「待命」模式会回到主屏持续监听，直到退出待命。第一次需要系统麦克风授权；来电或其他 App 占用麦克风时会被系统暂停，结束后自动恢复。**屏幕共享 / 录屏 / 通话也可能占用麦克风**，这时 App 仍能启动监听但拿到的是全零音频，系统也不会显示橙色麦克风标志；先关闭这些功能。
- **粘贴**首次会弹 iOS 的「允许粘贴」确认（模型会看到并点「允许粘贴」）；系统不会让 App 绕过这个弹窗。剪贴板来源有时会显示当前输入法（如微信输入法），这是 iOS 的归属显示。
- **SkyPilot 键盘需要一次性手动启用**（系统设置 → 通用 → 键盘 → 键盘 → 添加新键盘 → SkyPilot 键盘），并打开「允许完全访问」才能读 App Group 的文字托盘。未启用时仍可用 `paste` 备用路径。部分 App 的搜索框只允许支持 ASCII 的键盘：扩展的 `IsASCIICapable` 已设为 true；如果长按地球键的输入法菜单里仍看不到 SkyPilot 键盘，先彻底关掉目标 App 重新打开，某些 App/字段仍会自行屏蔽第三方键盘。
- 百炼 Qwen-Audio-Realtime 走服务端 VAD 时会自动生成模型文本回复，我们只取输入转写事件、不把这些回复显示/发送给 Agent；仍可能产生少量模型输出 token。需要控制费用可在百炼控制台设置额度。
- 需要模型支持 **Chat Completions 的图像输入 + 工具调用**；新模型若只支持 Responses API 的工具调用，需要换模型或改 `Decide.complete`。OpenRouter 默认 Claude Haiku 5.5 是上游验证可用选项。
- 不能绕过 Face ID / 锁屏密码 / 支付确认；系统安全提示仍由机主操作。
- iOS 只允许同时一个 VPN；运行 SkyPilot 的回环 VPN 时 Tailscale 等其他 VPN 会被停用，蜂窝数据下首次连接可能需要关闭蜂窝数据（上游已知问题）。
- 当前构建省略 AgentWidget 只是测试签名的工作区折中；用 Xcode 的完整团队签名构建会重新包含它。
- 模型/语音服务计费、数据合规请按各自服务商条款处理；请只操作你自己的设备和账号，重要操作前保留人工确认。

## 开源协议与来源

本项目以 **GNU Affero General Public License v3.0 only（AGPL-3.0-only）** 开源发布。完整条款见 [LICENSE](LICENSE)，版权与修改声明、上游来源见 [NOTICE.md](NOTICE.md)。

- 你可以自由使用、修改、再分发；再分发时必须保留本许可证和署名声明。
- 如果你分发修改后的版本，或通过网络向用户提供修改后的版本，必须同时以 AGPL-3.0 提供对应的完整源码。
- 提交贡献即表示你同意按 AGPL-3.0-only 授权你的贡献，详见 [CONTRIBUTING.md](CONTRIBUTING.md)。
- 本项目是 [iphone-use-app](https://github.com/EliotAndres/iphone-use-app) 的衍生作品，不是 OpenAI 官方产品，与 OpenAI 没有关联。用户可见产品名为 SkyPilot，工程名/部分内部标识符沿用历史名 Skydive。

第三方组件与参考：[idevice](https://github.com/jkcoxson/idevice)（MIT）、[StikDebug](https://github.com/StikDebug/StikDebug)（AGPL-3.0）、[LocalDevVPN](https://github.com/jkcoxson/LocalDevVPN)、[DeveloperDiskImage](https://github.com/doronz88/DeveloperDiskImage)、[esp32-iphone-agent](https://github.com/onehumanbeing/esp32-iphone-agent)（MIT）。具体署名见 [NOTICE.md](NOTICE.md)。
