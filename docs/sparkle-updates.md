# 给下一个 Mac App 接入 Sparkle 2

适用于通过 Developer ID 签名、公证并直接分发的 macOS App。VoiceInput 的参考实现是 `ef7bb09`，使用 Sparkle 2.10.1、SwiftPM 和手工组装的 `.app`。正式分发使用公证 DMG 和 Sparkle。TestFlight 仅用于单独指定的测试，沙盒会限制跨应用文字插入。

## 哪些可以直接用

| 入口 | 在下一个项目中的用法 |
|---|---|
| [embed-sparkle.sh](../scripts/embed-sparkle.sh) | **可原样复制**到使用相同 SwiftPM 二进制依赖的项目。传入 SwiftPM 构建目录、已组装的 App 路径和 Developer ID Application 签名身份。脚本会查找 macOS 的 Sparkle.framework、复制到 App 的 Frameworks 目录，再从内到外签名 XPC 服务、辅助程序和框架。调用方最后签整个 App。 |
| Sparkle 官方的 `generate_keys`、`generate_appcast`、`sign_update` | **直接使用同版本官方发行包的工具**。分别用于生成签名密钥、生成带签名的更新列表、独立验证签名。它们不在本仓库。 |
| [build-and-install.sh](../scripts/build-and-install.sh) 和 [build-dmg.sh](../scripts/build-dmg.sh) | **作为模板移植**。复用原地安装、嵌入框架、签名、公证和装订票据的顺序。替换可执行文件名、App 名称、Bundle ID、安装路径、图标、entitlements、签名身份和产物命名；Personal 分支是 VoiceInput 的历史配置。日常打包使用已实际运行的签名 App；`--from-source` 会重建。 |
| [release.yml](../.github/workflows/release.yml) | 可参考 CI 中嵌入框架与签名的顺序。该工作流按标签重新构建 DMG。若要交付本机已验收的精确构建，应上传本机验收的同一份 DMG，并用它生成更新列表。 |
| [publish-testflight.sh](../scripts/publish-testflight.sh) | 专用于 VoiceInput 已配置的 App Store Connect 应用和内部组。接入 Sparkle 或做本机升级演练都用不到它。 |

在原生 macOS 构建机上，组装好 App 后、给外层 App 签名前执行以下命令。变量分别指向该项目的构建目录、App、签名身份和 entitlements 文件。在 VM 中用 VoiceInput 的既有宿主桥接方式调用，见两个构建脚本中的子 shell `source` 用法。若 Xcode 已负责嵌入和签名框架，沿用 Xcode 的流程，避免重复嵌入。

```bash
bash scripts/embed-sparkle.sh "$BUILD_DIR" "$APP_BUNDLE" "$SIGNING_IDENTITY"
codesign --force --options runtime --timestamp --sign "$SIGNING_IDENTITY" \
  --entitlements "$APP_ENTITLEMENTS" "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"
```

## 每个项目单独配置

| 位置 | 必须决定或替换的内容 |
|---|---|
| [Package.swift](../Package.swift) | SwiftPM target 链接 Sparkle，运行时搜索路径包含 `@executable_path/../Frameworks`。本例固定官方二进制包版本和 SHA-256；调整版本时一起更新下载地址与校验值，并核对最低 macOS 版本。 |
| [Info.plist](../Info.plist) 的应用身份 | 使用本项目既有的 `CFBundleIdentifier`、`CFBundleName` 和安装路径。相邻更新的 `CFBundleVersion` 必须递增；显示版本 `CFBundleShortVersionString` 可以相同。保留该 App 原有的签名团队、权限配置和数据位置。 |
| 更新源和密钥 | `SUFeedURL` 指向本项目固定的 HTTPS 更新列表；`SUPublicEDKey` 填对应的 Ed25519 公钥。为新项目准备更新签名密钥，私钥由发布者保管并备份，App 和仓库中只放公钥。Developer ID 证书、公证 API 凭证和 Sparkle 更新签名密钥分别用于不同步骤。 |
| 更新策略 | 复用已验证的配置：`SURequireSignedFeed=true`、`SUVerifyUpdateBeforeExtraction=true`、`SUEnableAutomaticChecks=true`。自动检查并提示用户确认安装，保留菜单栏「检查更新…」。更新列表和下载包都校验签名。 |
| [菜单实现](../Sources/VoiceInput/VoiceInputApp.swift) | App 级持有 `SPUStandardUpdaterController`，将「检查更新…」绑定到 `checkForUpdates:`。替换 VoiceInput 的 Bundle ID 判断。若同一份源码也用于 TestFlight，让该目标独立构建，外部更新入口只放在 Developer ID 版。 |
| 安装与公证 | 为本项目选择稳定的安装路径、暂存目录和公证凭证。VoiceInput 的宿主桥接、证书自动发现、API 凭证加载均属本机环境配置，迁到其他构建机时单独设置。 |

## 先用两个公证构建在本机验收

1. 准备同一 App 的 A、B 两个构建，B 的构建号更高。两个都嵌入相同的更新公钥，都通过 Developer ID 签名、Apple 公证和 `stapler validate`。A 的测试用 `SUFeedURL` 指向本机回环地址；本次用 HTTP 测试，只在 A 的测试配置中启用 `NSAllowsLocalNetworking`。B 可以直接带将来要用的正式 HTTPS 地址。
2. 建一个只放 **B 的公证 DMG** 的测试目录，用回环地址提供该目录。下面是在 Mac 上复现的示例。先生成更新列表，再启动服务；构建 A 时写入的端口和文件名要与这里一致。`SPARKLE_BIN` 指向官方工具目录，`KEY_FILE` 是限发布者读取的私钥文件，`FEED_DIR` 是测试目录。如果使用钥匙串，将两个命令的 `--ed-key-file "$KEY_FILE"` 换成 `--account "$KEY_ACCOUNT"`。

   ```bash
   "$SPARKLE_BIN/generate_appcast" --ed-key-file "$KEY_FILE" \
     --download-url-prefix "http://127.0.0.1:$PORT/" --maximum-deltas 0 "$FEED_DIR"
   "$SPARKLE_BIN/sign_update" --ed-key-file "$KEY_FILE" --verify "$FEED_DIR/appcast.xml"
   python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$FEED_DIR"
   ```

3. 从稳定安装路径运行 A。记录当时实际权限、词典与规则的条数和内容摘要、历史文件数、记录数和每个文件的摘要。云端占位文件先读回再计算；在发起升级前取最后一次快照，避免把用户刚新增的记录计为差异。
4. 在 A 的菜单中点「检查更新…」，确认界面显示 A → B，选择安装并重新启动。检查回环服务收到了更新列表和 DMG 的请求。读取**运行路径上的 App** 的版本，验证代码签名和 Gatekeeper，并与 B 的公证包内容比对。
5. 在 B 中重新检查系统实际报告的权限、关键数据摘要和历史界面的可读性，结束后关掉回环服务。VoiceInput 于 2026-12-08 完成 **1.1.2（305 → 306）** 演练：辅助功能和麦克风均保持已授权；11 个专名、26 条规则、10 个月的 3,835 条历史摘要一致，新版历史窗口读出当月 77 条。本次检查了麦克风授权状态，未实录音频。下个 App 应用自己的权限和数据做同样的升级验证。

## 正式开放更新

1. 核对发布提交、显示版本和递增的构建号，运行回归测试。用 `./scripts/build-dmg.sh --universal` 从发布源码制作通用 DMG。确认 Apple 公证通过，票据有效，挂载后验证 App 身份、签名、两种架构和 Gatekeeper。后续步骤使用这一份文件。
2. 使用 `build-<构建号>` 作为 GitHub Release 标签，指向发布提交。旧的 `v*` 标签会触发另一套重新构建流程。上传 `VoiceInput-<版本>-<构建号>.dmg`，从公开地址下载并比对 SHA-256。
3. 将这份 DMG 放入独立目录，按上面的命令运行 `generate_appcast`，下载目录用 `https://github.com/liuhao04/VoiceInput/releases/download/build-<构建号>/`。核对构建号、下载链接、文件长度及签名。发布 `updates/appcast.xml` 到 main，再从 App 内置的 `SUFeedURL` 取回并验证签名和下载包。改动 XML 后必须重新签名。
4. 未集成 Sparkle 的旧版和 TestFlight 版需要先安装一次 DMG。已接入 Sparkle 的 Developer ID 版也可用「检查更新…」升级。自动检查从正式发布的 308 通用包开始生效。

上游参考：[Sparkle 接入文档](https://sparkle-project.org/documentation/)、[更新发布与签名](https://sparkle-project.org/documentation/publishing/)。
