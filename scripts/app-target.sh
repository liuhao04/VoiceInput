#!/usr/bin/env bash

# Optional developer-host integration. Public checkouts have no local scheduler.
voiceinput_desktop_phase() {
  local tools="$1/.local/bin" title="$2"
  shift 2
  if [[ -x "$tools/desktop-queue" ]]; then
    if [[ -z "${MAC_DESKTOP_REQUEST:-}" ]]; then
      exec python3 -B "$tools/resource_policy.py" desktop-dev "$title" /bin/bash "$@"
    fi
    "$tools/desktop-queue" check dev "$MAC_DESKTOP_REQUEST" || exit $?
  fi
}

# UI tests must share /Applications, /tmp and the process table with the app.
# Build in the caller first, so VM Swift/codesign retain their GUI broker shims.
voiceinput_reexec_on_host() {
  if [[ "$(uname -s)" == Linux ]]; then
    if ! command -v hostexec >/dev/null 2>&1; then
      echo "macOS UI tests require the hostexec bridge." >&2
      exit 1
    fi
    exec hostexec /usr/bin/env "CODEX_THREAD_ID=${CODEX_THREAD_ID:-${CLAUDE_SESSION_ID:-}}" \
      "MAC_DESKTOP_REQUEST=${MAC_DESKTOP_REQUEST:-}" /bin/bash "$@"
  fi
  voiceinput_desktop_phase "$HOME" "VoiceInput · $(basename "$1")" "$@"
}

# Composite suites keep compilation, network checks and report generation outside the desktop queue.
voiceinput_desktop_command() {
  local home="$HOME"
  local -a bridge=()
  if [[ "$(uname -s)" == Linux ]]; then
    home="${MAC_HOME:-/Users/$USER}"
    bridge=(hostexec)
  fi
  if [[ -x "$home/.local/bin/desktop-queue" ]]; then
    python3 -B "$home/.local/bin/resource_policy.py" desktop-dev "VoiceInput · $(basename "$1")" ${bridge[@]+"${bridge[@]}"} "$@"
  else
    ${bridge[@]+"${bridge[@]}"} "$@"
  fi
}

voiceinput_target_usage() {
  cat <<'USAGE'
Target options:
  --distribution  Use /Applications/VoiceInput.app (default)
  --personal      Use ~/Applications/VoiceInput Personal.app
USAGE
}

voiceinput_configure_target() {
  local target="${1:-distribution}"

  case "$target" in
    distribution)
      VOICEINPUT_TARGET="distribution"
      VOICEINPUT_APP_PATH="/Applications/VoiceInput.app"
      VOICEINPUT_BUNDLE_ID="com.voiceinput.mac"
      VOICEINPUT_BUILD_FLAG="--distribution-only"
      VOICEINPUT_LOG_FILE="$HOME/Library/Logs/VoiceInput.log"
      ;;
    personal)
      VOICEINPUT_TARGET="personal"
      VOICEINPUT_APP_PATH="$HOME/Applications/VoiceInput Personal.app"
      VOICEINPUT_BUNDLE_ID="com.voiceinput.mac.personal"
      VOICEINPUT_BUILD_FLAG="--personal-only"
      VOICEINPUT_LOG_FILE="$HOME/Library/Logs/VoiceInput Personal.log"
      ;;
    *)
      echo "Unknown VoiceInput target: $target" >&2
      return 2
      ;;
  esac

  VOICEINPUT_EXE="$VOICEINPUT_APP_PATH/Contents/MacOS/VoiceInput"
  export VOICEINPUT_TARGET VOICEINPUT_APP_PATH VOICEINPUT_BUNDLE_ID VOICEINPUT_BUILD_FLAG VOICEINPUT_EXE VOICEINPUT_LOG_FILE
}

voiceinput_require_installed() {
  if [[ ! -x "$VOICEINPUT_EXE" ]]; then
    echo "VoiceInput $VOICEINPUT_TARGET app not found at $VOICEINPUT_EXE" >&2
    echo "Run ./scripts/build-and-install.sh $VOICEINPUT_BUILD_FLAG first." >&2
    return 1
  fi
}

voiceinput_kill_target() {
  local pids
  pids="$(pgrep -f "$VOICEINPUT_EXE" 2>/dev/null || true)"
  for pid in $pids; do
    [[ -n "$pid" ]] || continue
    kill "$pid" 2>/dev/null || true
  done
}

voiceinput_print_target() {
  echo "Target: $VOICEINPUT_TARGET"
  echo "App: $VOICEINPUT_APP_PATH"
  echo "Bundle ID: $VOICEINPUT_BUNDLE_ID"
}
