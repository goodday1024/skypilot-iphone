# NOTICE / Attribution

Copyright (C) 2026 SkyPilot contributors.

**SkyPilot（iPhone / iPad）** is an unofficial independent project and is not affiliated with, endorsed by, or sponsored by OpenAI or any other project with a similar name.

It is a modified derivative of **iphone-use-app** by Eliot Andres and contributors:

- Source: https://github.com/EliotAndres/iphone-use-app
- License: GNU Affero General Public License v3.0 (see `LICENSE`)

Modifications in this repository include, without limitation:

- the SkyPilot product name and a SwiftUI home, task/thread, sidebar, onboarding and settings design;
- mid-run steering that cancels an in-flight model request and re-observes the latest live screen frame, plus the on-device standby/listening mode;
- built-in DeepSeek/OpenAI/OpenRouter/custom chat provider selection with per-provider Keychain keys, selectable reasoning effort and provider-specific reasoning parameters;
- provider-independent voice transcription (OpenRouter `input_audio` JSON, OpenAI-compatible multipart and Qwen realtime), including its settings UI;
- a SkyPilot keyboard extension using the App Group text tray, with a clipboard fallback;
- on-device pairing support for iOS 27 and multi-mirror Developer Disk Image downloads;
- iPad layout/rotation/touch support, the Live Activity widget and a loopback VPN transport.

The product interaction concept is inspired by **OpenAI Skydive** (https://openai.com/index/meet-skydive/) and the **Codex** interface. No OpenAI logo, code, or official affiliation is used.

Other upstream projects credited in the app and README:

- **idevice** (https://github.com/jkcoxson/idevice) — MIT
- **StikDebug** (https://github.com/StikDebug/StikDebug) — AGPL-3.0 (tunnel / pairing-file / DDI concepts)
- **LocalDevVPN / StosVPN** (https://github.com/jkcoxson/LocalDevVPN) — see upstream
- **DeveloperDiskImage** mirror (https://github.com/doronz88/DeveloperDiskImage) — see upstream
- **esp32-iphone-agent** (https://github.com/onehumanbeing/esp32-iphone-agent) — MIT (model provider and picker design)

This project is distributed under the GNU Affero General Public License, version 3.0 only
(AGPL-3.0-only). If you redistribute a modified version, or make a modified version available to
users over a network, you must provide the corresponding source and keep the same license.
The full terms are in [LICENSE](LICENSE).
