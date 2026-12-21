# 参与贡献

感谢你愿意改进 SkyPilot。

## 许可

本项目采用 **GNU Affero General Public License v3.0 only（AGPL-3.0-only）**。
提交 Pull Request、补丁或其他贡献，即表示你确认自己有权提交这些内容，并同意将其按
AGPL-3.0-only 授权。请只提交你有权发布的代码、图片和文字。

## 提交前

- 先阅读 [README.md](README.md) 的「运行与构建」。
- 不要提交 API Key、`pairingFile.plist`、`.mobileprovision`、设备序列号/UDID、
  签名凭据、个人截图或真实用户数据。
- 模型/语音服务相关的改动，请说明在哪些服务商和模型上验证过；未验证的情况直接写明。
- 涉及真实设备的操作（点击、输入、支付、删除、发消息等）请保留确认与安全边界，
  不要在测试中绕过锁屏或验证码。
- 如改动需要重新生成 idevice FFI，请同时更新 `idevice-patch/` 和
  `scripts/build-idevice.sh`，但不要提交编译生成的 `.a` 文件。

提交一个清楚、聚焦的 PR 即可；如果是不确定的设计，请先开 Issue 讨论。
