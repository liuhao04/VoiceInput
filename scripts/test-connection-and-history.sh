#!/usr/bin/env bash
# 独立回归夹具：不依赖 SwiftPM 测试 target，不读写用户历史或凭证。
set -euo pipefail
cd "$(dirname "$0")/.."
TEST_DIR="/Users/${USER}/.cache/voiceinput-regression"
mkdir -p "$TEST_DIR"
run_native() {
    if [[ "$(uname -s)" == Linux ]]; then hostexec "$@"; else "$@"; fi
}
swiftc Sources/VoiceInput/HistoryWindow.swift scripts/history-regression/main.swift -o "$TEST_DIR/history-test"
run_native "$TEST_DIR/history-test"
bash scripts/asr-connection-regression/test.sh
