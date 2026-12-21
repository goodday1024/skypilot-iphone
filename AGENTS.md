# SkyPilot (iPhone) — working notes

This is an AGPL-3.0 fork/redesign of EliotAndres/iphone-use-app. The runtime is entirely on the
iPhone: built-in Packet Tunnel loopback VPN -> CoreDevice tunnel -> idevice FFI (screenshots, HID
touch/type, app launch) -> vision model tool loop. Read README.md first; it records what was
verified on the physical iPhone 15 Pro Max (iOS 27.3) and what was not.

## Layout

- `iPhoneUse/Agent/`: `AgentView.swift` (home + sidebar), `TaskThreadView.swift` (thread + live
  stage + viewers), `ComposerView.swift` (shared Codex-style composer), `PhoneAgent.swift` (loop,
  steering race), `Decide.swift` (model request/tools), `Voice.swift`, `LLMSettings.swift`,
  `BackgroundVoiceListener.swift`, `QwenRealtimeClient.swift`.
- `iPhoneUse/Settings/`: `SkydiveSettingsView.swift` is the current Codex-style settings; old
  `SettingsView.swift` now only holds nested model/connection/DDI/background screens and pickers.
- `iPhoneUse/Device/`: VPN/connection, CoreDevice session, DDI download, LiveScreen, PairingFileStore.
- `TunnelProvider/`, `AgentWidget/`, `SkydiveKeyboard/`, `Shared/`: built-in loopback extension,
  Live Activity, the App-Group-backed keyboard (uses `UITextDocumentProxy.insertText`, no clipboard
  prompt), shared AppIntent attributes and `KeyboardTray`.
- `iPhoneUse/idevice/`: `idevice.h`, built device `libidevice_ffi.a`; `sim/libidevice_ffi.a` is
  built separately. Rebuild with `scripts/build-idevice.sh` / `scripts/build-idevice.sh sim`.

## Build & test

Simulator (UI):
```
xcodebuild -project Skydive.xcodeproj -scheme Skydive -configuration Debug \
  -destination 'platform=iOS Simulator,id=5F90D3B6-1495-45C0-92E9-D14047D23F57' \
  -derivedDataPath .build/DerivedData CODE_SIGNING_ALLOWED=NO \
  LIBRARY_SEARCH_PATHS='$(PROJECT_DIR)/iPhoneUse/idevice/sim' build
```
UI harness (standalone xcodegen project): `cd UITests && xcodegen generate`, then
`xcodebuild test -project UITests/SkydiveUITestsHarness.xcodeproj -scheme SkydiveUITests -destination 'platform=iOS Simulator,id=<SIM>' -derivedDataPath .build/UIDerived CODE_SIGNING_ALLOWED=NO`.
The test runner uses `XCUIApplication(bundleIdentifier: "com.skydive.iphone")`; install the built
app first. If tests report 0 tests after editing the test source, regenerate and remove
`.build/UIDerived`. On a fresh app install the default provider is DeepSeek; model API key blank.

Physical device ad-hoc (no Xcode account, single distribution profile with Network Extension):
```
DEVICE_UDID=... TEAM_ID=... SIGN_IDENTITY='...' PROFILE_PATH='...' \
PAIRING_FILE='.../pairingFile.plist' ./scripts/install-iphone.sh
```
The script derives `BASE_BUNDLE_ID` from the supplied profile, signs `TunnelProvider.appex` with
the **same** profile as the app, omits `AgentWidget` when it needs a second App ID, installs, and
copies the pairing file into the app container. The profile/cert/pairing file are user-supplied and
are not in this repo. (The current open-source snapshot has no install-iphone.sh; use Xcode's
automatic signing or sign the built bundle manually.)

Useful debug launch arguments (Debug/UI test builds only):
- `-demoChat YES` + optional `-demoAutoAnswer YES`: scripted Codex-UI demo using bundled
  `iPhoneUse/Demo/demo-step-*.jpg`; does not use a model or device.
- `-startRoute settings`: open Settings immediately for screenshots.
- `-agentScript 'wait 1; shot a; open com.apple.mobilenotes; wait 2; shot b; home'`: deterministic
  device-control test. Logs/screenshots go to the app's Documents. On the physical iPhone, pull with
  `xcrun devicectl device copy from ... --source Documents/agent.log --destination ...`.
- `xcrun devicectl device capture screenshot --device UDID --destination out.png` captures the real
  phone screen.

## Decisions / gotchas

- **Pairing:** in-app first-time RPPairing (`tunnel_create_rppairing` with a fresh key over the
  loopback VPN) was implemented and tested on iOS 27.3; the device resets the connection. It was
  removed from the UI (`DevicePairingService` deleted). Do not re-add a promise of Mac-free first
  pairing without a new OS capability. Current device has a pre-filled pairing file, so runtime
  works. `PairingFileStore.prepareURL()` copies `Documents/pairingFile.plist` to
  `Library/Application Support/Pairing/`.
- **Live observation / steering:** `PhoneAgent.loop` calls `device.agentScreenshot()`, which
  returns the newest `LiveScreen` JPEG when available, else a CoreDevice PNG. `steer()` bumps
  `steerEpoch` and appends `(text, epoch)` to `queuedSteers`; `decideWhileListening` races the
  `Decide.next` task against the epoch every 120 ms, cancels on a steer, discards the draft
  history, and retries with the fresh screenshot. `consumeSteers(through:)` preserves steers that
  arrived after the winning request so none are lost. Maintain this invariant if editing!
- **Providers:** chat `LLMProvider` = `.deepSeek`, `.openAI`, `.openRouter`, `.custom` (plus
  `.qwenRealtime`, voice only); each has its own Keychain key in `apiKey.<raw>`. Model IDs are
  stored per provider at `agentModelID.<raw>`.
  Chat uses `/chat/completions` with tools. Defaults: DeepSeek `deepseek-flash`, OpenAI `gpt-5.4`
  (Chat Completions tool calling + vision; GPT-6.1 Terra tool calling requires Responses API, so
  not the default), OpenRouter `anthropic/claude-haiku-5.5`. Per-provider voice key is the same
  `apiKey.<raw>` entry; `voiceProviderRaw == ""` follows the chat provider. Voice providers are
  independent and include OpenAI/OpenRouter/custom; DeepSeek is not offered for voice.
- **Voice troubleshooting / diagnostics:** `AgentTrace.log` writes `Documents/agent-trace.log`
  only in Debug builds or with the Release launch argument `-skydiveTrace YES`; it records standby,
  audio chunk levels, Qwen server event types and transcripts. `BackgroundVoiceListener` and
  `VoiceRecorder` each have their own copy of `installTap`; change both when touching conversion.
  Continuous listening uses `AVAudioSession` `.playAndRecord` / `.default` / `.defaultToSpeaker`
  (same recording shape as manual voice). If live voice gets silence and the system has no orange
  mic indicator, check for an active screen sharing / screen recording / call session first: it can
  hold the microphone and give the app exact-zero PCM without an error. The screen-sharing issue
  was the root cause of the 2026-12-20 "standby voice does nothing" report.
- **Reasoning effort:** `ReasoningEffort` (automatic/off/low/medium/high/max) is persisted in
  `llmReasoningEffort` and passed via `LLMConfig.provider` + `reasoningEffort`. Mapping in
  `Decide.complete`: DeepSeek sends `reasoning_effort` with `thinking` (off disables it; medium
  maps to high), OpenAI/custom send top-level `reasoning_effort`, OpenRouter sends
  `reasoning.effort`; automatic sends nothing. DeepSeek thinking responses require echoing
  `reasoning_content` in history on tool-carrying turns — preserve it in `reply`. A reasoning/thinking
  400 falls back to automatic once (`reasoningUnsupported`); mandatory-thinking models that reject
  `off` are remembered in `reasoningRequired`.
- **Voice transport:** OpenRouter -> JSON `input_audio` base64 WAV; other OpenAI-compatible ->
  multipart/form-data (`file`, `model`, optional `language`). `LLMSettings.voiceConfig` supplies
  endpoint/key/model/language/format to `VoiceRecorder`. `voiceModel` is shared and resets to the
  provider default when `voiceProviderRaw` changes.
- **Continuous background listening:** `PhoneAgent.startKeepAlive()` calls
  `BackgroundVoiceListener.shared.start()`; `stopKeepAlive()` stops it. The listener is task-scoped
  (not idle), requests microphone permission once, keeps an `AVAudioEngine` tap alive via the
  audio background mode, and suspends `BackgroundAudioManager` while it owns the session. It is
  enabled by default through `LLMSettings.backgroundListeningEnabled`; toggling it mid-task
  starts/stops the listener from the Voice settings view. For `.qwenRealtime` voice
  (`qwen-audio-3.1-realtime-*`), `QwenRealtimeSession` streams PCM16 16 kHz mono over
  `wss://<host>/api-ws/v1/realtime?model=…` with server VAD and consumes only
  `conversation.item.input_audio_transcription.*` events (ignore response.*). Manual press-to-talk
  creates the same session with `turnMode: .pushToTalk` (session.update turn_detection null):
  stream PCM -> `input_audio_buffer.commit` -> if no transcript after 1.2 s send `response.create`
  as fallback. `session.update` omits `input_audio_transcription` when language is auto (matches
  the quickstart; transcription is enabled by default) and only adds `language` when chosen. The
  one-shot error includes sent-audio seconds and received event-type counts for diagnosis. For all other voice
  providers the listener runs its own energy VAD, queues WAV utterances and calls
  `VoiceRecorder.transcribe`. A transcript calls `PhoneAgent.shared.receiveVoice(text)` (standby idle
  starts a task; otherwise it steers when running); stop cancels queued work and bumps the listener generation. `-disableBackgroundListening YES` skips it for
  deterministic `-agentScript` runs.
- **Qwen realtime provider:** `.qwenRealtime` is an `LLMProvider` case for voice only. It is
  excluded from `LLMProvider.chatProviders` (used by `LLMSettingsView`). Voice provider options are
  `[.qwenRealtime, .openRouter, .openAI, .custom]`; default model is
  `qwen-audio-3.1-realtime-flash`, keychain key `apiKey.qwenRealtime`, base
  `https://dashscope.aliyuncs.com/compatible-mode/v1`, WS URL derived as `/api-ws/v1/realtime`.
  `LLMSettings.init` migrates an old `custom` voice config with a `qwen-audio…realtime…` model to
  `.qwenRealtime` and copies the custom Keychain key. A custom provider with such a model also
  derives the WS URL. `VoiceConfig.realtimeURL != nil` is the realtime marker.
- **Paste tool:** the agent tool is now `paste` (not `type`; `type` remains a dispatch alias).
  `PhoneAgent.perform` is async; it awaits `MainActor.run { UIPasteboard.general.string = text }`
  then calls `DeviceSession.agentPaste()` -> `probe_paste` (idevice HID GUI 0xE3 + V 0x19). iOS
  shows an "允许粘贴" confirmation (often attributed to the current IME); the tool description
  tells the model to tap Allow and verify with a screenshot. `-agentScript ... paste 你好…` works
  for device tests. Changing probe.rs requires rebuilding both static libs and updating
  `iPhoneUse/idevice/idevice.h`.
- **System prompt & wait tool:** `LLMSettings.defaultSystemPrompt` is a concise (~4k char) priority-
  ordered iPhone playbook (safety, screen/navigation, text input, common cases, recovery). A 9k-char
  version on 2026-12-19 was too verbose and made the model worse, so it was cut back; do not
  re-expand it. `Wait` was added to the tool schema (`Decide.tools`); `PhoneAgent` handles it with
  `Task.sleep` and skips the usual 1 s post-action delay. `SkydiveKeyboard` has a "删除一字" button
  (`deleteBackward`) and a 60 pt insert button. The test device had no stored `agentSystemPrompt`,
  so the new default is active; users with a saved custom prompt must merge/reset manually. Switching to the SkyPilot keyboard is a LONG-PRESS on the globe/next-keyboard key then choosing it from the menu (not repeated taps to cycle). Added
  an "IF THE KEYBOARD DOES NOT APPEAR" action list (label/chip vs editable area, wait, one refocus,
  dismiss menu, scroll/close sheet, back/reopen, home+open_app once, ask; type() doesn't open the
  keyboard).
- **Stale LiveScreen fallback + screenshot recovery:** `LiveScreen` records `latestAt`;
  `agentScreenshot()` requests `jpeg(maxAge: 3.0)` and falls back to a CoreDevice PNG when the
  stream stops updating. `hasStaleFrame` tells `PhoneAgent.captureScreenshot` to stop/restart the
  LiveScreen after that fallback so repeated probe_screenshots do not become the steady state
  (several such calls at 20:13 ended in `BrokenPipe / channel closed`). On any screenshot error,
  captureScreenshot retries up to 3 times: stop LiveScreen, rebuild tunnel via
  `DeviceSession.startTunnel()` (or `Connection.shared.connect(force:true)`), restart LiveScreen,
  wait 0.8s, try again. Previously one BrokenPipe ended the whole task. Keep this recovery: the
  fallback plus repeated probe_screenshot while the stream is active is fragile.
- **Keyboard typing (primary input path):** the agent `type` tool now calls
  `KeyboardTray.stage(text)` which writes `skydive-pending-text.txt` into the App Group container;
  the `SkydiveKeyboard` extension (UIInputViewController) polls that file, shows an orange
  "插入文字" button, and inserts via `textDocumentProxy.insertText` (Unicode, no paste prompt).
  Its "切换键盘" button calls `advanceToNextInputMode`. Full Access must be enabled once in
  Settings; test it with `hasFullAccess` (not container availability, see the iPad gotcha above).
  Without it the extension shows the guidance. The `type` tool is for
  staging, NOT ASCII key injection; `runScript`'s "type" command still calls `agentType` for old
  deterministic tests. The keyboard target is in the project (product `$(BASE_BUNDLE_ID).SkydiveKeyboard`)
  and `SKYDIVE_APP_GROUP` (project default `group.com.skydive.iphone`, overridden from the supplied
  profile by `install-iphone.sh`) feeds `SkydiveAppGroup` in both Info.plists and the entitlement.
  The install script now signs/embeds the keyboard with app-group entitlements (and the tunnel
  with its own). The model prompt was updated because no custom agentSystemPrompt is stored on the
  test device; if a user has a stored custom prompt, they need the keyboard instructions added
  (or reset "自定义指令").
- **DDI:** `DeveloperDiskImageService` uses jsDelivr mirrors first, then raw.github, github, ghproxy;
  DDI download previously surfaced NSURLErrorBadURL ("bad URL") in Connection because the error
  always appends `Target: 10.7.0.1:49152 (Bonjour)`. On the physical test device the full Cryptex DDI
  was pre-copied into `Documents/DDI` (plus `MountMethod` = `cryptex`) to unblock. The UI path
  remains.
- **Identity:** project target is still internally named `iPhoneUse`, product/display name SkyPilot,
  bundle id default `com.skydive.iphone`, extension ids use `$(BASE_BUNDLE_ID).TunnelProvider` and
  `.AgentWidget`. Info.plist URL schemes support `skydive://` and legacy `iphoneuse://`. Keychain
  service is `com.skydive.iphone`. `LoopbackVPN.providerID` derives from the running bundle id.
- **License:** AGPL-3.0. Keep `LICENSE` and `NOTICE.md`; this is an unofficial concept, not affiliated
  with OpenAI. Do not delete upstream attribution.

- **On-device pairing (iOS 27):** `OnDevicePairingManager` calls `pairable_host_prepare` for a fresh
  identity and TXT records, opens an IPv6 dual-stack TCP listener, publishes
  `_remotepairing-pairable-host._tcp` with `NetService` (NSBonjourServices now lists it), and hands
  the accepted fd to `pairable_host_accept_fd` (callback shows a 6-digit PIN + local notification).
  On success it writes via `rp_pairing_file_write` and `PairingFileStore.replace`, then
  Connection.connect. It holds BackgroundAudioManager to stay alive while the owner is in Settings
  and requires local-network + notification permission + Wi-Fi. Every start makes a new host
  identity; retries of the same Settings attempt reuse it. The accept-loop worker frees the RPC
  host handle after the loop exits (never free from `cancel`). `IdeviceBridge` was made internal
  for its FFI error conversion. UI: Settings → 本机配对（iOS 27） (`OnDevicePairingView`, inserted
  above 配对文件) and `SettingsCard` is now internal. Guarded with `if #available(iOS 27.0, *)`.
  The prior on-device `tunnel_create_rppairing` attempt is not the same thing and remains removed.
  **Critical retry invariant:** keep the `NetService` advertised and the listener accepting while a
  Settings attempt is in progress. Only stop them on success, cancel, publish failure or accept
  failure. Stopping on TCP accept made iOS say "配置被打断" as soon as the PIN appeared (the phone
  still shows the same host for retry). `pairable_host_accept_fd` is called again on the same host
  handle after a wrong PIN; keep the same host identity, it emits a fresh PIN. The worker frees the
  host after its accept loop exits; manager code never frees it. A small secret-free trace is in
  `Library/Caches/ondevice-pairing.log`. Real-device verification is still pending; the user's
  iPad has the app installed (bundle id `com.skydive.iphone`) and must reinstall the updated IPA
  with their signing method (we can't sign it: the supplied profile only has the iPhone UDID).

- **iPad / universal UI:** the project is `TARGETED_DEVICE_FAMILY = "1,2"` with
  `INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad` allowing all 4 orientations (iPhone stays
  portrait). On iPad regular width (iPad idiom + `.regular` horizontal size class) `AgentView`
  renders a persistent `SidebarOverlay(persistent: true)` and a centred main column capped at
  820pt; narrow/split and iPhone use the old drawer layout. Settings content is capped at 760pt.
  Settings sheets use `.presentationSizing(.page)`. `sdDeviceName` (SkydiveTheme.swift) makes user
  copy say iPad/iPhone appropriately. Verify in the iPad Pro 13-inch (M5) simulator; however the
  supplied signing profile includes only the iPhone UDID, so the user's physical iPad can't be
  installed with it. Builds installed on iPad need re-signing with an iPad-included profile.
- **Keyboard: Full Access vs App Group (iPad gotcha):** `containerURL == nil` does **not** mean
  Full Access is off. Use `UIInputViewController.hasFullAccess` for the "需要完全访问权限"
  state. On a signing without the App Group entitlement the keyboard now enters
  "剪贴板备用模式": `PhoneAgent` type's `KeyboardTray.stage` fails → `stageOnPasteboard` puts the
  text under the custom pasteboard type `com.skydive.pending-text`; the keyboard reads it only
  in `insertPendingText` (user tap; required by iOS paste privacy), clears it and calls
  `textDocumentProxy.insertText`. If the App Group is available, the existing file tray is used.
  `hasFullAccess` must be re-read on `viewWillAppear` / timer (toggling it in Settings may not
  restart the extension). To avoid clipboard mode, both the app and the SkydiveKeyboard target
  need App Group `group.com.skydive.iphone` in their signed entitlements. The user's iPad
  `com.skydive.iphone` install (signed by their own method) reports no App Group container via
  devicectl (`ContainerLookupErrorDomain 7`), while the iPhone group.e91… container works.
- **iPad touch rotation (critical):** the iPad's display is mounted landscape while the HID
  touch panel's 0..65535 frame is "device held upright". `probe_display_orientation` in
  `idevice-patch/probe.rs` (added after rebuilding both static libs/header) connects to
  `com.apple.coredevice.deviceinfo` and invokes `com.apple.coredevice.feature.getdisplayinfo`,
  returning `"currentOrientation,nativeOrientation"` for the primary non-external display.
  `IdeviceBridge.displayTouchTurn` sums their quarter turns; `IdeviceBridge.touchPanelPoint`
  applies the inverse. On this iPad, `currentOrientation=rot0`, `nativeOrientation=rot270` →
  screenshot land coords need 90° rotation. A failed call falls back to turn 0 and logs via
  `appLog`; watch `Library/Caches/display-orientation.log` (written on iPad for each touch) if hit
  testing still fails. `agentTouch` calls the probe per gesture; do not move it to only
  `agentScreenshot` because orientation may change between steps. `-agentScript "orientation"` calls
  `agentDisplayOrientation()` and writes its raw result to `Documents/agent.log`.
- **Vision screenshot size:** `Decide.shrink` now caps width 900 / height 1000 instead of a fixed
  width 450. iPhone shots are ~460x1000 (nearly unchanged); iPad landscape is 900x620 instead of
  450x310. Keep the returned `image.size` for tool-coordinate normalization.
- **「待命」mode:** user-facing two-character name = 待命. `PhoneAgent.isStandby` +
  `isStandbyStarting` + `standbyNotice`; `enterStandby()` validates model problem / voiceConfig /
  backgroundListeningEnabled, starts keepalive/listener and calls `DeviceSession.agentHome()` via
  `Connection.connect()`. `BackgroundVoiceListener` now routes every transcript to
  `PhoneAgent.receiveVoice(text)`, not just `steer`: with isStandby and idle it calls
  `run(prompt:)`; during a task it calls `steer`; `isStandbyExitCommand` (结束本次任务/结束待命/
  stop listening/短句“结束吧”…) exits the mode. `leaveStandby()` cancels the task, stops the listener,
  and clears state. In standby, `run` completion does NOT stop keepalive (`keepAliveHeld` makes
  start/stop idempotent because enterStandby already started it); `run()`'s done branch does not
  `agentLaunch` SkyPilot while standby, so idle can keep staring at the current screen/Home. Normal
  tasks still stop keepalive. VoiceSettings toggling/onAppear must include `agent.isStandby`.
  UI: HomeScreen standbyPanel (开启/结束 + notice), TaskThread header/bottom bar 结束待命, Composer
  listenerLine. No new mode is persisted across app kills. `-demo`/UI tests do not power the state
  machine; use real device + voice to verify.
- **Screenshot frame:** `LiveStage` uses `previewAspectRatio` (the latest shot's aspect, otherwise
  the key window's aspect) instead of the old fixed `canvasW * 19.5 / 9`; on wide containers it
  allows a 300pt canvas, and the side text uses `minHeight` rather than a fixed phone height.
  `ThreadEntryRow` thumbnails also derive their size from the image aspect (max 120x117). Wide
  iPad shots therefore get a tablet frame and are not cropped into the iPhone frame. `ShotAspectImage`
  already aspect-fit. Re-run the iPad demo after changing this.
- **Logo:** SkydiveMark.png and AppIcon-1024.png now use a rounded triangle cursor (3 rounded
  corners, no tail) instead of the old tailed pointer. Background flower retained. If regenerating,
  keep both assets in sync. The AppIcon is the mark scaled to 760pt on a 1024 blue gradient.
- **Do not put sensitive values in docs:** profile/pairing/keychain data are not included.

## Known unresolved

- The dev environment has no Qwen/Bailian key, so the realtime WebSocket flow was verified on the
  user's iPhone with their key (2026-12-20: standby and live steering worked after shutting down
  screen sharing, which had been occupying the mic). Manual push-to-talk is not independently
  replayed. Other HTTP voice paths follow the OpenAI-compatible docs.
- Free Apple IDs can't sign Network Extension; use paid team, or `BUILTIN_VPN=NO` + external
  LocalDevVPN (not the default and not the requested UX).
- The full Xcode signed build includes AgentWidget; ad-hoc single-profile install script removes it.
