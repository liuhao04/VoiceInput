# VoiceInput 自动化测试系统使用指南

## 概览

完全自动化的测试系统，包含构建、功能测试、UI 验证、性能监控等全面测试能力。

## 快速开始

### macOS 与 Linux VM 共用入口

Claude Code 和 Codex 使用同一套命令。VM 需要现有 `swift`、`codesign` GUI 工具桥和
`hostexec` 宿主桥，当前目录必须位于共享的 `/Users` 下。`scripts/local-env.sh` 是本机适配，
不入库；不要把宿主的 `/Applications` 或 `/tmp` 当成 VM 中的同名目录。

- `ci-test.sh --build-only`：Swift 单元测试 + Release 构建，不安装、不递增版本。
- `ci-test.sh --asr-only`：真实 ASR 协议测试，需要网络和有效凭证；Python 环境按平台
  隔离为 `asr_test/.venv-linux` / `.venv-darwin`，不覆盖另一平台的虚拟环境。
- ASR 凭证默认取 Distribution 的 `credentials.json`；VM 使用 `/Users/$USER` 下的宿主文件。
  显式覆盖用 `VOICEINPUT_CREDENTIALS_FILE` 或 `VOLC_APP_ID` / `VOLC_ACCESS_TOKEN`，不要打印值。
- E2E 和粘贴冒烟脚本自动在宿主执行 UI 部分。E2E 默认先经调用侧工具桥构建安装；
  已安装时可用 `--skip-build`。这些测试会切换前台窗口、暂时退出 VoiceInput，结束后重新打开。
- 下载的公开语音样本持久缓存在 `data/test-fixtures/`，后续复用，目录不入库。
- 真麦克风测试需要用户实际说话；mock 音频 E2E 通过不等于麦克风采集已验收。

日常只维护 Distribution。Personal 的路径和身份保留，但除非用户明确要求，不构建或启动。

### 运行完整测试
```bash
./scripts/comprehensive-test.sh
```
- ✅ 12 项全面测试
- 📊 精美 HTML 报告
- 📸 自动截图
- 🔔 macOS 通知

### 运行 CI 测试（最快）
```bash
./scripts/ci-test.sh
```
- Python 协议验证
- Swift 编译检查
- 适合快速验证

### 运行 E2E 测试
```bash
# 模拟音频测试
./scripts/e2e-test-app.sh --distribution --skip-build

# 真实麦克风测试（5秒录音）
./scripts/e2e-test-mic.sh 5 --distribution --skip-build
```

### 推荐测试顺序
日常验证 Distribution 版时，按这个顺序跑：

```bash
# 1. 快速编译和协议检查
./scripts/ci-test.sh

# 2. 真实 app 粘贴路径，验证 TextEdit 注入和剪贴板恢复
./scripts/paste-smoke-test.sh --distribution --no-relaunch

# 3. mock 音频 E2E，验证 ASR 协议到 TextEdit 注入
./scripts/e2e-test-app.sh --distribution --skip-build

# 4. 真实麦克风 E2E，验证麦克风采集、ASR 和 TextEdit 注入
./scripts/e2e-test-mic.sh 10 --distribution --skip-build
```

Personal 版使用同一套脚本，把 `--distribution` 换成 `--personal`。需要先安装目标版本：

```bash
./scripts/build-and-install.sh --distribution-only
./scripts/build-and-install.sh --personal-only
```

### 麦克风设备切换回归

安装当前版本后运行 `./scripts/e2e-test-audio-route.sh`。默认输入需为外接麦克风，
机器需有内置麦克风。测试使用已安装 Distribution app，在同一进程、同一个采集对象内
切换外接/内置输入四次，读回实际 HAL 设备 ID，并在每次切换稳定后断言持续收到新 PCM 包。
随后验证停止后切换设备不会自行录音，以及同进程再次开始录音正常。结束时恢复原默认输入，
重新打开正常模式的 app。测试会暂时改变系统默认输入，请避免在通话中运行。
此测试不调用 ASR，也不要求说话；通过表示设备绑定和音频采集恢复正常，不代表听写内容验收。

支持 44.1/48 kHz 的外接麦克风还需运行 `./scripts/e2e-test-audio-route.sh --audio-rate-test`。
此模式在同一进程录音期间改变同一设备的采样率，检查每次变化后持续产生 PCM，
并将采集层的异步失败计入测试失败；结束时恢复原采样率与默认设备。不要在通话中运行。
它覆盖“设备 ID 不变、硬件格式改变”的恢复路径：旧实现使用 input node 缓存的 outputFormat，
引擎重建后仍可能没有回调；当前实现按 inputFormat 配置 tap，配置通知与 PCM 看门狗共同触发恢复。
配置通知也会在自身启动后到达，必须检查实际格式、引擎运行状态及 PCM 活动，不能无条件重启。
采样率测试由 `audio-route-guard.py` 在独立父进程中监督：开始前保存默认输入的 UID 与采样率，
子进程正常退出、失败、被终止或超时后先停止并等待子进程，再通过 CoreAudio 恢复并读回确认，
最后重新打开 app。状态目录为 `~/.cache/voiceinput-audio-route/state`；文件锁防止并行测试。
无法确认旧 app 或测试子进程停止时，不修改音频设置、不删除快照，也不重新打开 app。
恢复失败同样返回失败、保留快照且不重新打开 app；下次运行先确认旧 app 停止再恢复，不覆盖未完成的恢复状态。
设备状态工具按源码与签名身份的哈希缓存：在独立临时目录编译、签名后原子发布，
已发布文件永不改写，避免并发启动在取得监督锁前覆盖另一测试正在使用的恢复工具。
监督进程自身被 SIGKILL 或机器断电无法即时执行清理，保留的快照用于下次运行恢复。

`./scripts/test-audio-recovery.sh` 不访问麦克风、不改变桌面：编译实际 `AudioCapture.swift`，
仅在 `AUDIO_CAPTURE_TESTING` 条件下注入虚拟设备、时钟与转换失败；生产构建不包含这些入口。
验证持续无 PCM、持续转换失败、重建失败的三次重试上限与单次错误回调，成功 PCM 重置预算、
恢复期间取消、失败后显式重启，以及健康状态不反复重建。另有监督进程的崩溃、信号、超时、
拒绝退出、进程检查失败、恢复失败重试及并发测试；启动器另测缓存不可变、源码更新、并发发布及签名失败。此脚本已接入 `ci-test.sh` 的构建检查阶段。
`./scripts/test-audio-recovery.sh --mutation-check` 还会故意放宽重试上限、错误更新 PCM 心跳，
要求两种错误都被断言捕获；这些改动只作用于临时副本。
若宿主 Gatekeeper 要求新生成的命令行程序签名，可设置 `VOICEINPUT_TEST_SIGNING_IDENTITY` 为
本机现有 Developer ID 证书名称；恢复测试脚本会签名普通和负向测试程序，路由测试脚本会签名设备状态工具，不使用 ad-hoc 签名。
负向测试将子进程退出码与宿主桥的连接错误分开记录，只有断言报错且退出码为 1 才算成功捕获。

2026-11-17 在 UGREEN USB MIC-CM564 上对照验证：旧采集实现两次切到 44.1 kHz 后均为 0 包；
修复后四次 44.1/48 kHz 切换的各 2 秒观测窗口均为 20 包，完整路由测试通过。
异常恢复复验在切到 44.1 kHz 后 SIGKILL 测试子进程，父进程恢复并读回确认原设备与 48 kHz；
在已安装的 1.1.2 build 300 上用当前监督与启动脚本复验通过（358 包），
并再次通过 SIGKILL 后恢复设备与 48 kHz 的检查；本次安装重试被其他项目的宿主构建锁阻止。
故障分支测试直接编译同一工作区源码：20 条断言、15 项进程保护与启动器测试及两种负向检查均通过。

### 持续测试模式
```bash
# 监控文件变化自动测试
./scripts/continuous-test.sh watch

# 定时测试（每 300 秒）
./scripts/continuous-test.sh continuous 300

# 单次运行
./scripts/continuous-test.sh once
```

## 测试脚本说明

| 脚本 | 功能 | 用途 |
|-----|------|------|
| `build-and-install.sh` | 构建并安装 | 开发时使用 |
| `ci-test.sh` | CI 快速测试 | Git hooks/CI |
| `e2e-test-app.sh` | E2E 模拟音频 | 功能验证 |
| `e2e-test-mic.sh` | E2E 真实麦克风 | 完整测试 |
| `auto-test-suite.sh` | 完整测试套件 | 全面验证 |
| `comprehensive-test.sh` | 综合测试 | 发布前测试 |
| `visual-test.py` | 视觉 UI 测试 | UI 验证 |
| `continuous-test.sh` | 持续测试 | 开发监控 |

## 测试输出

### 报告位置
```
/tmp/voiceinput_test_results/
├── report_*.html          # HTML 测试报告
├── screenshots/           # 截图
│   ├── *_menubar_*.png
│   ├── *_e2e_*.png
│   └── ...
└── *.log                  # 详细日志

/tmp/voiceinput_visual_tests/
└── visual_test_report_*.json  # JSON 结构化报告
```

### E2E 结果文件
E2E 脚本会写入：

```bash
/tmp/voiceinput_e2e_result.json
```

`e2e-test-mic.sh` 会额外写入麦克风采集诊断：

```json
{
  "diagnostics": {
    "pcmPackets": 104,
    "pcmBytes": 332320
  }
}
```

含义：
- `pcmPackets > 0` 且 `pcmBytes > 0`：App 已经采集并向 ASR 发送 PCM 音频。
- `pcmPackets = 0` 或 `pcmBytes = 0`：优先检查麦克风输入设备、权限、录音窗口时机。
- `pcmPackets > 0` 但 `recognized` 为空：音频送出去了，但 ASR 没返回可用文本；优先检查说话音量、语音时机、背景噪声和 ASR 服务状态。

### 查看报告
测试完成后会自动打开 HTML 报告，也可以手动打开：
```bash
open /tmp/voiceinput_test_results/report_*.html
```

## 测试前提

### 必需权限
1. **麦克风权限** - 用于音频采集测试
2. **辅助功能权限** - 用于 UI 自动化测试
3. **屏幕录制权限** - 用于截图（通常自动授予终端）

### 首次运行
首次运行可能需要授予权限：
```bash
# 系统偏好设置 → 安全性与隐私 → 隐私
# 勾选：
# - 辅助功能：Terminal/iTerm
# - 屏幕录制：Terminal/iTerm
```

## 开发工作流

### 1. 修改代码前
```bash
# 运行基准测试
./scripts/comprehensive-test.sh
```

### 2. 开发过程中
```bash
# 启动监控模式（自动检测变化并测试）
./scripts/continuous-test.sh watch
```
或者手动运行快速测试：
```bash
./scripts/ci-test.sh
```

### 3. 提交代码前
```bash
# 运行完整测试
./scripts/comprehensive-test.sh
```

### 4. 发布版本前
```bash
# 运行所有测试（包括真实麦克风）
./scripts/comprehensive-test.sh
./scripts/paste-smoke-test.sh --distribution --no-relaunch
./scripts/e2e-test-app.sh --distribution --skip-build
./scripts/e2e-test-mic.sh 10 --distribution --skip-build
```

## 测试覆盖

### 构建系统
- ✅ Swift 编译
- ✅ 版本号自动递增
- ✅ App bundle 创建
- ✅ 安装到固定路径
- ✅ 自动重启

### 协议层
- ✅ WebSocket 连接
- ✅ 二进制协议（header + payload）
- ✅ Gzip 压缩首包
- ✅ 音频流传输
- ✅ 识别结果接收

### 核心功能
- ✅ 麦克风采集（16kHz mono 16bit）
- ✅ 音频格式转换
- ✅ 流式识别
- ✅ 文字粘贴
- ✅ F5 热键（手动测试）

### UI
- ✅ 菜单栏图标
- ✅ 版本号显示
- ✅ 浮动面板
- ✅ 日志文件访问

### 系统集成
- ✅ 进程管理
- ✅ 日志记录
- ✅ 剪贴板操作
- ✅ 权限检查

## 故障排除

### 测试失败：找不到 VoiceInput 进程
**原因：** E2E 测试后 app 自动退出
**解决：** 重新启动 app
```bash
open /Applications/VoiceInput.app
# 或个人版：
open ~/Applications/VoiceInput\ Personal.app
```

### 测试失败：无法访问菜单栏
**原因：** 缺少辅助功能权限
**解决：** 授予终端辅助功能权限
```
系统偏好设置 → 安全性与隐私 → 隐私 → 辅助功能 → 勾选 Terminal
```

### 测试失败：Protocol test failed
**原因：** 网络问题或 API 配置错误
**解决：**
1. 检查网络连接
2. 验证 `Sources/VoiceInput/Config.swift` 中的 API 配置

### 真实麦克风 E2E 没有识别文字
先查看脚本输出里的 `诊断`，或打开 `/tmp/voiceinput_e2e_result.json`。

- `pcmPackets = 0` 或 `pcmBytes = 0`：测试期间没有采集到 PCM 数据。检查系统输入设备、麦克风权限，以及是否在录音窗口内说话。
- `pcmPackets > 0` 且 `recognized` 为空：音频已经发送给 ASR，但服务端没有返回文本。重新用更清晰、更长的句子测试；如果持续复现，再检查网络和 ASR 服务状态。
- `recognized` 有值但 `documentText` 为空：识别成功但粘贴失败，优先跑 `./scripts/paste-smoke-test.sh --distribution --no-relaunch`。

### Python 环境问题
**解决：** 重新创建虚拟环境
```bash
cd asr_test
rm -rf .venv
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
```

## CI/CD 集成

### GitHub Actions 示例
```yaml
name: Test
on: [push, pull_request]
jobs:
  test:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v2
      - name: Run tests
        run: ./scripts/ci-test.sh
```

### Git Hook 示例
```bash
# .git/hooks/pre-commit
#!/bin/bash
./scripts/ci-test.sh || {
    echo "❌ 测试失败，提交已取消"
    exit 1
}
```

## 性能基准

### 测试时间
- `ci-test.sh`: ~10 秒
- `e2e-test-app.sh`: ~15 秒
- `comprehensive-test.sh`: ~60 秒
- `e2e-test-mic.sh`: ~10 秒（5秒录音 + 5秒处理）

### 资源使用
- 内存：< 100MB（运行时）
- CPU：< 5%（空闲时）
- 磁盘：~250KB（app）

## 最佳实践

1. **频繁运行 CI 测试**：快速验证，适合开发时
2. **发布前运行完整测试**：确保所有功能正常
3. **使用监控模式开发**：实时反馈代码质量
4. **保留测试报告**：用于回归对比
5. **定期清理测试输出**：避免占用过多磁盘空间

```bash
# 清理测试输出
rm -rf /tmp/voiceinput_*
```

## 扩展测试

### 添加新测试
在 `comprehensive-test.sh` 中添加：
```bash
echo -e "${BLUE}[N/12]${NC} 新测试名称..."
if 测试命令; then
    record_test "测试名称" "pass" "详细信息"
else
    record_test "测试名称" "fail" "失败原因"
fi
```

### 自定义测试参数
编辑脚本顶部的配置变量。

## 支持

遇到问题？
1. 查看 `TEST_REPORT.md` 了解最新测试结果
2. 检查 `/tmp/voiceinput_*.log` 详细日志
3. 运行 `./scripts/ci-test.sh` 快速诊断

---

**自动化测试让开发更安心！🚀**
