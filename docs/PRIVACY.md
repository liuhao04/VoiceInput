# 隐私政策 / Privacy Policy

> 最后更新：2026-09-03（新增 AI 修正相关内容）

[English](#english) | 中文

VoiceInput 是一个开源的 macOS 菜单栏语音输入工具。本政策说明本应用在本地和传输过程中如何处理你的数据。

## 数据在哪里、归谁处理

| 数据 | 本地存储 | 上传 | 备注 |
|---|---|---|---|
| **麦克风音频** | 不存储 | 仅在录音过程中实时加密流式发送给火山引擎 ASR 服务完成识别 | 录音停止后内存中的音频即被释放；本应用不会将完整录音写入磁盘，也不会将音频发送到除火山引擎之外的任何服务器 |
| **识别结果文本** | 默认保存到 `~/Library/Mobile Documents/com~apple~CloudDocs/VoiceInput/history/` 下的 JSONL 历史文件；可在设置中关闭历史记录，或切换到 `~/Library/Application Support/<App Name>/history/` 仅本地保存 | 若开启 AI 修正，会发送给所选修正服务商（见下方专门一节） | iCloud Drive 目录是否同步到 Apple iCloud 由你的 macOS 系统设置决定（不是本应用的行为）。设置页提供关闭历史、清空历史、打开历史目录和切换仅本地存储 |
| **凭证**（火山引擎 App ID / Access Token / Resource ID / 热词表 ID；AI 修正的服务商 API Key） | `~/Library/Application Support/<App Name>/credentials.json`（权限 `0600`，例如 `VoiceInput` 或 `VoiceInput Personal`） | 不上传（API Key 仅作为请求头随每次修正请求发给对应服务商，用于身份认证，不会被记录或转发到其他地方） | 仅在调用对应服务的 API 时作为身份认证头发送 |
| **应用设置**（触发键、快捷键、识别模式、AI 修正开关等） | UserDefaults（`com.voiceinput.mac.plist`） | 不上传 | — |
| **AI 修正上下文**（最近最多 30 条你已采纳的识别文本，见下方专门一节） | UserDefaults（`com.voiceinput.mac.plist`，字段 `recentContext`），带时间戳、超过 12 小时自动失效 | 仅在你开启 AI 修正后，随每次修正请求发给所选服务商，用于判断话题连续性和用词习惯 | 未开启 AI 修正时仍会在本地累积（供开启后立即可用），但不会被发送到任何地方 |
| **专名词典**（你声明的专有名词，见下方专门一节） | UserDefaults（`com.voiceinput.mac.plist`，字段 `properNouns`） | 仅在你开启 AI 修正后，随每次修正请求发给所选服务商 | 未开启 AI 修正时纯本地存储，不发送 |
| **敏感应用黑名单**（前台是这些 app 时不发修正请求，见下方专门一节） | UserDefaults（`com.voiceinput.mac.plist`，字段 `sensitiveAppBundleIDs`） | 不上传 | 存的是应用 Bundle ID 列表，用于本地判断，本身不含你的任何内容 |
| **本地日志** | `~/Library/Logs/VoiceInput.log` | 不上传 | 记录连接状态、错误信息、版本号、AI 修正的请求/响应文本等调试信息。可从菜单栏 > 打开日志文件查看内容 |

## 本应用不收集

- ❌ 不收集任何用于识别个人身份的信息
- ❌ 不内置分析、埋点、遥测、崩溃上报（Crash Reporter）
- ❌ 不使用第三方 SDK 追踪用户行为
- ❌ 不在后台上传任何数据到作者控制的服务器（本项目没有任何服务端组件）

## 第三方服务：火山引擎豆包 ASR

本应用的语音识别功能依赖 [火山引擎](https://www.volcengine.com/) 的语音识别 API。当你按下触发键开始录音时：

1. 麦克风采集的音频经过本地降采样（16 kHz / 单声道 / 16-bit PCM）
2. 通过 TLS 加密的 WebSocket 连接（`wss://openspeech.bytedance.com`）发送给火山引擎
3. 火山引擎返回识别文本，结果在本地显示并插入到当前输入框

音频数据在火山引擎侧的处理方式请参考 [火山引擎隐私政策](https://www.volcengine.com/docs/6256/64902) 以及《[语音技术产品服务协议](https://www.volcengine.com/docs/6561/135969)》。火山引擎是独立于本应用的服务商，对其处理行为我们不承担责任。

## 第三方服务：AI 修正（默认关闭）

AI 修正是一个**可选功能，默认关闭**，需要你在设置里手动开启并填写服务商的 API Key 才会生效。开启前，应用会用一个原生弹窗一次性明确告知下面这些内容；这一节是它的完整版本。

**开启后，每次你点「修正」按钮，都会把下面三类内容发送给你选择的修正服务商（目前支持智谱 GLM，`https://open.bigmodel.cn`）：**

1. **这一次的识别文本**——也就是你刚刚说的这句话（未开启修正时这段文本只走 ASR 和粘贴，不经过这个环节）
2. **最近最多 30 条你已经采纳的历史输入**（`Config.recentContextEntries`，超过 12 小时自动失效），用于帮助模型判断你的话题和用词习惯，从而正确处理"claude"和"cloud"这类同音但含义不同的词。这些内容本身平时只存在本机 UserDefaults 里，只有在你触发一次修正时才会被读取并发送
3. **你在「专名词典」设置里声明的专有名词列表**（`Config.properNouns`），只有词、没有映射关系，帮助模型识别你常用的专有名词的正确写法

服务商收到这些内容后返回修正后的文本，应用只用返回结果覆盖面板显示内容，供你确认后再决定是否采用——详见 `README.md` 或 `CLAUDE.md` 里"AI 修正"一节描述的交互设计。**修正是全文替换式的批阅流程，绝不会未经你确认直接改写已经粘贴到其他应用里的文本。**

**已有的两道保护措施**（`docs/ai-correction-product-spec.md` §4.3、§6.4）：

- **敏感应用黑名单**：录音开始时的前台应用若命中黑名单（默认包含 1Password、钥匙串访问、系统设置、macOS「密码」App、Bitwarden 等，可在设置里增删），点「修正」时**完全不会发出请求**——不是发了再丢弃结果，是请求本身不会被构造和发送。这条黑名单只能识别到"当前是哪个原生应用"，识别不到浏览器里具体打开的是哪个网页，所以在浏览器里对着银行/支付页面用语音输入时，这条防线不生效，请自行判断是否使用 AI 修正
- **长度护栏**：修正结果如果相对原文变化超过约 30%，会被自动判定异常、丢弃改用原文，防止模型"改过头"（悄悄删掉大段内容，或塞入不相关内容）

**你的控制权**：

- 随时可以在设置的「AI 修正」标签页关闭这个功能——关闭后，识别结果只经过本地的替换规则处理，不再有任何内容发送给第三方
- 敏感应用黑名单和专名词典都可以在设置界面自行增删
- API Key、上下文、专名词典和黑名单都只存在本机，本应用不会把它们上传到任何服务器（包括发起修正请求时，专名词典和黑名单本身也不会作为整体上传——黑名单只用于本地判断"要不要发"，只有专名词典的内容会随修正请求发出）

各服务商对收到内容的具体处理方式，请参考其各自的隐私政策；智谱 GLM 见 [智谱 AI 隐私政策](https://open.bigmodel.cn/dev/law)。这些服务商是独立于本应用的第三方，对其处理行为我们不承担责任。

## 系统权限

本应用需要以下 macOS 权限，用途如下：

| 权限 | 用途 |
|---|---|
| 麦克风 | 录音用于识别，不录音时不读取 |
| 辅助功能（Accessibility） | 监听全局触发键 / 模拟 `Cmd+V` 将识别结果粘贴到前台应用 |

系统弹窗会在首次使用时请求授权。拒绝后可以在「系统设置 → 隐私与安全性」里再次授予或撤销。

## 你的控制权

- **卸载**：删除 `VoiceInput.app` 即卸载。可同时清理下列目录以移除所有本地数据：
  - `~/Library/Application Support/VoiceInput/` 和/或 `~/Library/Application Support/VoiceInput Personal/`（凭证）
  - `~/Library/Mobile Documents/com~apple~CloudDocs/VoiceInput/history/`（识别历史）
  - `~/Library/Application Support/VoiceInput/history/` 和/或 `~/Library/Application Support/VoiceInput Personal/history/`（仅本地识别历史）
  - `~/Library/Logs/VoiceInput.log`（日志）
- **识别历史控制**：在设置页可以关闭历史记录、清空当前历史目录、打开历史目录，或切换到仅本地存储
- **AI 修正控制**：在设置的「AI 修正」标签页可以随时关闭这个功能、更换服务商、编辑敏感应用黑名单，在「专名词典」标签页可以编辑会被送入修正请求的专有名词列表
- **撤销系统权限**：在「系统设置 → 隐私与安全性 → 麦克风 / 辅助功能」中解除授权

## 变更

本政策的任何变更将通过更新本文件并在 [CHANGELOG.md](../CHANGELOG.md) 中公告。最后更新时间见页首。

## 联系

有问题请通过 [GitHub Issues](https://github.com/liuhao04/VoiceInput/issues) 提交反馈。

---

<a id="english"></a>

## English Summary

VoiceInput is an open-source macOS menu bar voice-to-text tool. This policy describes how the app handles your data locally and in transit.

- **Microphone audio** is streamed in real time over TLS WebSocket to Volcano Engine's ASR service for transcription. Audio is **not written to disk** by the app. It is released from memory after each recording.
- **Transcribed text** is stored by default under `~/Library/Mobile Documents/com~apple~CloudDocs/VoiceInput/history/` as JSONL history files. You can disable history, clear history, open the history directory, or switch history storage to local-only under `~/Library/Application Support/<App Name>/history/` in Settings. Whether the iCloud Drive directory syncs to Apple iCloud is controlled by your macOS system settings, not by this app.
- **Credentials** (Volcano Engine App ID / Access Token / Resource ID / Boosting Table ID; the AI correction provider's API Key) are stored locally at `~/Library/Application Support/<App Name>/credentials.json` (chmod `0600`, for example `VoiceInput` or `VoiceInput Personal`) and only sent to the corresponding service for API authentication.
- **Logs** (`~/Library/Logs/VoiceInput.log`) contain connection status, errors, version info, and (when AI correction is on) the request/response text used for correction. They are not uploaded.
- **No analytics, telemetry, or crash reporting** of any kind. The project has no server component controlled by the author.

### Third-party service: Volcano Engine ASR

Audio data is sent to [Volcano Engine](https://www.volcengine.com/)'s ASR API for recognition. Their data handling is governed by the [Volcano Engine Privacy Policy](https://www.volcengine.com/docs/6256/64902) and [Speech Product Service Agreement](https://www.volcengine.com/docs/6561/135969). Volcano Engine is an independent service provider; we are not responsible for their practices.

### Third-party service: AI correction (opt-in, off by default)

AI correction is an **optional feature, off by default**. You must explicitly enable it and provide a provider API Key in Settings. Before it can be turned on for the first time, a native alert explains — and this section is the full version of — what gets sent.

**Once enabled, every time you tap "修正" (Correct), three things are sent to your chosen provider (currently GLM by Zhipu AI, `https://open.bigmodel.cn`):**

1. **The current transcription** — the sentence you just spoke.
2. **Up to the last 30 previously adopted transcriptions** (`Config.recentContextEntries`, each expiring after 12 hours), used to help the model infer topic and word-choice habits (e.g. telling "Claude" apart from the similar-sounding "cloud"). This context otherwise only lives in local UserDefaults and is read only when you trigger a correction.
3. **Your proper-noun dictionary** (`Config.properNouns`) — a plain word list (no mapping rules) that helps the model recognize the correct spelling of names/terms you use.

The provider returns corrected text, which only replaces the panel's preview content for your review before you decide to accept it — correction is a reviewable, whole-text replacement flow and **never silently rewrites text you have already pasted elsewhere**.

**Two safeguards already in place** (see `docs/ai-correction-product-spec.md` §4.3 / §6.4):

- **Sensitive-app blocklist**: if the frontmost app when you started recording matches the blocklist (default includes 1Password, Keychain Access, System Settings, the macOS "Passwords" app, Bitwarden; editable in Settings), tapping "Correct" **never sends a request at all**. This match is by app Bundle ID only — it cannot see which page is open inside a browser, so banking/payment pages inside a browser tab are not covered; use your own judgment there.
- **Length guardrail**: if the corrected result's length differs from the original by roughly more than 30%, it is discarded automatically and the original text is used instead, to catch the model silently dropping or injecting content.

**Your control**: turn AI correction off anytime in Settings (nothing further is sent once off); edit the sensitive-app blocklist and proper-noun dictionary in Settings; all of the API Key, context, dictionary, and blocklist stay local — the app never uploads them as a whole (the blocklist itself is only used for the local send/don't-send decision and is never sent to any server; only the dictionary's contents accompany each correction request as described above).

See the provider's own privacy policy for how they handle received content; for GLM see [Zhipu AI Privacy Policy](https://open.bigmodel.cn/dev/law). These providers are independent third parties; we are not responsible for their practices.

### macOS permissions

- **Microphone** — required to capture audio during recording.
- **Accessibility** — required for global hotkey monitoring and simulating `Cmd+V` to paste recognized text.

### Your control

- Uninstall by removing `VoiceInput.app`. To wipe all local data, also remove `~/Library/Application Support/VoiceInput/` and/or `~/Library/Application Support/VoiceInput Personal/`, `~/Library/Mobile Documents/com~apple~CloudDocs/VoiceInput/history/`, any local-only history directory under Application Support, and the matching log file under `~/Library/Logs/`.
- AI correction can be turned off, switched to a different provider, or have its sensitive-app blocklist and proper-noun dictionary edited at any time in Settings.
- Revoke system permissions at any time from **System Settings → Privacy & Security**.

### Contact

Open an issue at [GitHub Issues](https://github.com/liuhao04/VoiceInput/issues).
