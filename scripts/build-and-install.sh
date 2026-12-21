#!/usr/bin/env bash
# build-and-install.sh — 构建并安装 VoiceInput（默认只装 Distribution 版）
#
#   分发版 (Distribution) —— 唯一在维护的版本:
#     - Bundle ID: com.voiceinput.mac
#     - App 名:    VoiceInput.app
#     - 安装位置:  /Applications/VoiceInput.app（不存在时自动创建）
#     - 原地替换 MacOS/Info.plist，保留 bundle 路径以保留 TCC 权限
#
#   个人版 (Personal) —— 2026-08-01 起停止维护/构建/使用:
#     - Bundle ID: com.voiceinput.mac.personal
#     - 安装位置:  ~/Applications/VoiceInput Personal.app
#     - 与分发版功能完全相同，唯一差别是菜单栏的紫色角标
#     - 仍可用 --personal / --personal-only 装，但日常不再需要
#
# 选项:
#   （无参数）            仅装 Distribution 版
#   --personal-only       仅装 Personal 版
#   --personal            额外也装 Personal 版
#   --both                两个都装
#   --skip-testflight     只在本机安装
#
# 正式分发 DMG（签名+公证）请用 ./scripts/build-dmg.sh

set -e
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

# 默认只装 Distribution（2026-08-01 起）：Personal 版已停止维护/构建/使用。
# 两个版本从同一份代码构建、功能完全相同，唯一差别是菜单栏的紫色角标，
# 日常同时装两个没有收益。要恢复装 Personal 用 --personal 或 --personal-only。
INSTALL_PERSONAL=false
INSTALL_DISTRIBUTION=true
for arg in "$@"; do
    case "$arg" in
        --skip-testflight)    : ;; # compatible with older test scripts
        --personal-only)      INSTALL_PERSONAL=true;  INSTALL_DISTRIBUTION=false ;;
        --personal)           INSTALL_PERSONAL=true ;;
        --distribution-only)  INSTALL_PERSONAL=false; INSTALL_DISTRIBUTION=true ;;
        --both)               INSTALL_PERSONAL=true;  INSTALL_DISTRIBUTION=true ;;
    esac
done

BUNDLE_ID_BASE="com.voiceinput.mac"
BUNDLE_ID="${BUNDLE_ID_BASE}.personal"
BUNDLE_NAME="VoiceInput Personal"

DIST_APP_PATH="/Applications/VoiceInput.app"

cd "$PROJECT_DIR"

# 可选的本机环境适配：如果存在 scripts/local-env.sh 就 source 它，由它定义
# host_exec（把 macOS 原生命令派发到实际的构建机）和 MAC_HOME（那台机器的家目录）。
# 文件不存在时就是最常见的情形——直接在这台 Mac 上构建。该文件不入库。
if [ -f "$SCRIPT_DIR/local-env.sh" ]; then
    # shellcheck source=/dev/null
    source "$SCRIPT_DIR/local-env.sh"
fi
declare -F host_exec >/dev/null || host_exec() { "$@"; }
: "${MAC_HOME:=${MAC_HOME:-$HOME}}"

# PlistBuddy 是绝对路径的 macOS 专有工具，统一经 host_exec 调，
# 这样在远程构建的场景下也能落到正确的机器上。
plistbuddy() { host_exec /usr/libexec/PlistBuddy "$@"; }

# 安装路径必须锚在真正跑 app 的那台 Mac 的家目录：权限绑在
# ~/Applications/VoiceInput Personal.app 这个具体路径上，路径错了权限就得重授。
INSTALL_DIR="${INSTALL_DIR:-$MAC_HOME/Applications}"
APP_PATH="$INSTALL_DIR/${BUNDLE_NAME}.app"

# 决定签名身份（两个版本共用）
# 自动检测本机开发者证书进行签名，保持代码身份一致，避免每次构建后重新授权权限。
# 可通过 SIGNING_IDENTITY 环境变量覆盖，设为 "none" 可跳过签名。
ENTITLEMENTS="$PROJECT_DIR/VoiceInput.entitlements"
SIGN_IDENTITY_EFFECTIVE=""
SIGNING_DISABLED=false
if [ "$SIGNING_IDENTITY" = "none" ]; then
    echo "Skipping code signing (SIGNING_IDENTITY=none)"
    SIGNING_DISABLED=true
elif [ -n "$SIGNING_IDENTITY" ]; then
    SIGN_IDENTITY_EFFECTIVE="$SIGNING_IDENTITY"
else
    AUTO_IDENTITY=$(host_exec security find-identity -v -p codesigning 2>/dev/null | grep "Developer ID Application" | head -1 | sed 's/.*"\(.*\)"/\1/' || true)
    if [ -z "$AUTO_IDENTITY" ]; then
        AUTO_IDENTITY=$(host_exec security find-identity -v -p codesigning 2>/dev/null | head -1 | sed 's/.*"\(.*\)"/\1/' || true)
    fi
    SIGN_IDENTITY_EFFECTIVE="$AUTO_IDENTITY"
fi

if [ "$SIGNING_DISABLED" != true ] && [ -z "$SIGN_IDENTITY_EFFECTIVE" ]; then
    echo "ERROR: No code signing identity found."
    echo "Install would not have a stable signed code identity or embedded microphone entitlement."
    echo "Install a Developer ID Application / Apple Development certificate, set SIGNING_IDENTITY, or explicitly set SIGNING_IDENTITY=none."
    exit 1
fi

if $INSTALL_DISTRIBUTION; then
    if $SIGNING_DISABLED || [[ "$SIGN_IDENTITY_EFFECTIVE" != "Developer ID Application:"* ]]; then
        echo "Distribution requires a Developer ID Application identity." >&2
        exit 1
    fi
    if host_exec test -d "$DIST_APP_PATH/Contents/_MASReceipt" || {
        host_exec test -d "$DIST_APP_PATH/Contents" && ! host_exec test -w "$DIST_APP_PATH/Contents";
    }; then
        echo "Migrate the existing installation in place using a notarized Developer ID build before updating." >&2
        exit 1
    fi
fi

# 每次 build 自动递增 CFBundleVersion（构建号），便于区分版本
PLIST="$PROJECT_DIR/Info.plist"
VOICEINPUT_BUILD_DIR="${VOICEINPUT_BUILD_DIR:-$PROJECT_DIR/.build}"
source "$SCRIPT_DIR/app-target.sh"
if [[ -z "${VOICEINPUT_QUEUED_VERSION:-}" ]]; then
    CURRENT=$(plistbuddy -c "Print :CFBundleVersion" "$PLIST" 2>/dev/null || echo "0")
    # Another local checkout/agent may have installed a newer build. Do not reuse
    # that number when switching back to this checkout.
    for installed_path in "$DIST_APP_PATH" "$APP_PATH"; do
        [ "$installed_path" != "$DIST_APP_PATH" ] || $INSTALL_DISTRIBUTION || continue
        [ "$installed_path" != "$APP_PATH" ] || $INSTALL_PERSONAL || continue
        INSTALLED=$(plistbuddy -c "Print :CFBundleVersion" "$installed_path/Contents/Info.plist" 2>/dev/null || echo "0")
        case "$INSTALLED" in ''|*[!0-9]*) continue ;; esac
        if [ "$INSTALLED" -gt "$CURRENT" ]; then CURRENT="$INSTALLED"; fi
    done
    NEXT=$((CURRENT + 1))
    plistbuddy -c "Set :CFBundleVersion $NEXT" "$PLIST"
    echo "Version: $(plistbuddy -c "Print :CFBundleShortVersionString" "$PLIST") (build $NEXT)"

    # Allow a local cache outside iCloud when FileProvider locks generated build files.
    # This changes only intermediate artifacts, never the installed app path or identity.
    echo "Building release..."
    swift build -c release --scratch-path "$VOICEINPUT_BUILD_DIR"

    # Re-enter just the replacement phase after admission, without a second bump.
    export VOICEINPUT_QUEUED_VERSION="$NEXT"
fi
voiceinput_desktop_phase "$MAC_HOME" "VoiceInput · Install" "$SCRIPT_DIR/build-and-install.sh" "$@"
if [[ "$(plistbuddy -c "Print :CFBundleVersion" "$PLIST")" != "$VOICEINPUT_QUEUED_VERSION" ]]; then
    echo "Build changed while waiting for the desktop" >&2
    exit 1
fi
unset VOICEINPUT_QUEUED_VERSION

sign_bundle() {
    local bundle="$1"
    ( source "$SCRIPT_DIR/embed-sparkle.sh" "$VOICEINPUT_BUILD_DIR" "$bundle" "${SIGN_IDENTITY_EFFECTIVE:-none}" )
    if [ "$SIGNING_DISABLED" = true ]; then
        echo "  Code signing explicitly skipped for $bundle"
        return 0
    fi
    echo "  Signing $bundle with: $SIGN_IDENTITY_EFFECTIVE"
    codesign --force --options runtime --sign "$SIGN_IDENTITY_EFFECTIVE" --entitlements "$ENTITLEMENTS" "$bundle"
}

# ---------- Personal 版 ----------
if [ "$INSTALL_PERSONAL" = true ]; then
    echo ""
    echo "=== Personal 版 ==="
    echo "Creating app bundle at $APP_PATH"

    # 若正在运行则先退出再替换文件。覆盖正在运行的已签名 Mach-O 会触发
    # macOS Code Signature Invalid / Invalid Page，表现为进程被系统杀掉。
    RUNNING_PID=$(host_exec pgrep -f "$APP_PATH/Contents/MacOS/VoiceInput" || true)
    if [ -n "$RUNNING_PID" ]; then
      echo "Stopping running Personal version (pid $RUNNING_PID)..."
      host_exec kill "$RUNNING_PID" || true
      sleep 1
    fi

    # 不要删除整个 app bundle，以保持权限
    mkdir -p "$APP_PATH/Contents/MacOS"
    mkdir -p "$APP_PATH/Contents/Resources"

    # 只替换可执行文件和 Info.plist
    cp "$VOICEINPUT_BUILD_DIR/release/VoiceInput" "$APP_PATH/Contents/MacOS/"
    cp "$PROJECT_DIR/Info.plist" "$APP_PATH/Contents/Info.plist"
    # Personal 版改写 bundle ID 和显示名（不污染源 plist）
    plistbuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$APP_PATH/Contents/Info.plist"
    plistbuddy -c "Set :CFBundleName ${BUNDLE_NAME}" "$APP_PATH/Contents/Info.plist"

    # 复制图标（如果存在）
    if [ -f "$PROJECT_DIR/Assets/AppIcon.icns" ]; then
        cp "$PROJECT_DIR/Assets/AppIcon.icns" "$APP_PATH/Contents/Resources/"
    fi

    sign_bundle "$APP_PATH"
    echo "Installed to $APP_PATH"

    # 提醒用户清理旧的 ~/Applications/VoiceInput.app（与 Personal 不同 bundle ID 的孤儿）
    OLD_APP_PATH="$INSTALL_DIR/VoiceInput.app"
    if [ "$APP_PATH" != "$OLD_APP_PATH" ] && [ -d "$OLD_APP_PATH" ]; then
        OLD_BID=$(plistbuddy -c "Print :CFBundleIdentifier" "$OLD_APP_PATH/Contents/Info.plist" 2>/dev/null || echo "?")
        echo ""
        echo "⚠️  发现旧的 ~/Applications/VoiceInput.app (bundle ID: $OLD_BID)"
        echo "    它和当前 Personal 版是不同 bundle ID，权限/凭证已迁移到 Personal 版。"
        echo "    可以安全删除：rm -rf \"$OLD_APP_PATH\""
    fi

    echo "Launching $BUNDLE_NAME..."
    open "$APP_PATH"
fi

# ---------- Distribution 版 ----------
if [ "$INSTALL_DISTRIBUTION" = true ]; then
    echo ""
    echo "=== Distribution 版 ==="
    # 注意：这一段所有落到 $DIST_APP_PATH 的文件操作都必须经 host_exec，
    # 因为 /Applications 未必在当前 shell 能直接看到的文件系统上。
    # Personal 版装在 ~/Applications，情况不同，可以本地直接操作。
    if ! host_exec test -d "$DIST_APP_PATH"; then
        # 首次安装：就地建出 bundle。之后每次构建都只替换里面的可执行文件和 Info.plist，
        # 路径和 bundle ID 从此不变，TCC 权限只需授权一次。
        # 要产给别人装的公证 DMG 仍然用 ./scripts/build-dmg.sh。
        echo "$DIST_APP_PATH 不存在，首次创建 bundle..."
        host_exec mkdir -p "$DIST_APP_PATH/Contents/MacOS"
        host_exec mkdir -p "$DIST_APP_PATH/Contents/Resources"
    fi

    echo "In-place updating $DIST_APP_PATH..."

    # 若正在运行则先停掉
    DIST_PID=$(host_exec pgrep -f "$DIST_APP_PATH/Contents/MacOS/VoiceInput" || true)
    if [ -n "$DIST_PID" ]; then
        echo "Stopping running Distribution version (pid $DIST_PID)..."
        host_exec kill "$DIST_PID" || true
        sleep 1
    fi

    # 只替换可执行文件和 Info.plist（保留 bundle 路径以保留 TCC 权限）
    host_exec cp "$VOICEINPUT_BUILD_DIR/release/VoiceInput" "$DIST_APP_PATH/Contents/MacOS/VoiceInput"
    host_exec cp "$PROJECT_DIR/Info.plist" "$DIST_APP_PATH/Contents/Info.plist"
    plistbuddy -c "Set :CFBundleIdentifier com.voiceinput.mac" "$DIST_APP_PATH/Contents/Info.plist"
    plistbuddy -c "Set :CFBundleName VoiceInput" "$DIST_APP_PATH/Contents/Info.plist"

    if [ -f "$PROJECT_DIR/Assets/AppIcon.icns" ]; then
        host_exec cp "$PROJECT_DIR/Assets/AppIcon.icns" "$DIST_APP_PATH/Contents/Resources/"
    fi

    sign_bundle "$DIST_APP_PATH"
    echo "Updated $DIST_APP_PATH"

    echo "Launching VoiceInput..."
    open "$DIST_APP_PATH"
fi
