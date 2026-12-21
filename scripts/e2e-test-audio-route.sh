#!/usr/bin/env bash
# Real microphone route regression; parent owns restoration even if app crashes.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/app-target.sh"
# Build the small state helper through the existing compiler bridge before stopping the app.
if [[ "$(uname -s)" == Linux ]]; then
  AUDIO_STATE_DIR="/Users/${USER}/.cache/voiceinput-audio-route"
else
  AUDIO_STATE_DIR="$HOME/.cache/voiceinput-audio-route"
fi
[[ "${VOICEINPUT_TEST_SIGNING_IDENTITY:-}" != - ]] || exit 1
mkdir -p "$AUDIO_STATE_DIR"
# Publish a fully built/signed helper under a content-addressed name. Never
# rewrite a published executable: another supervisor may need it for cleanup.
TOOL_KEY=$(python3 - "$SCRIPT_DIR/audio-device-state.swift" "${VOICEINPUT_TEST_SIGNING_IDENTITY:-}" <<'PYKEY'
import hashlib, pathlib, sys
print(hashlib.sha256(pathlib.Path(sys.argv[1]).read_bytes()+b'\0'+sys.argv[2].encode()).hexdigest())
PYKEY
)
AUDIO_STATE_TOOL="$AUDIO_STATE_DIR/audio-device-state-$TOOL_KEY"
if [[ ! -x "$AUDIO_STATE_TOOL" ]]; then
  TOOL_STAGE=$(mktemp -d "$AUDIO_STATE_DIR/preparing.XXXXXX")
  trap 'rm -rf "$TOOL_STAGE"' EXIT
  swiftc "$SCRIPT_DIR/audio-device-state.swift" -o "$TOOL_STAGE/audio-device-state"
  if [[ -n "${VOICEINPUT_TEST_SIGNING_IDENTITY:-}" ]]; then
    codesign --force --options runtime --sign "$VOICEINPUT_TEST_SIGNING_IDENTITY" "$TOOL_STAGE/audio-device-state"
  fi
  # Atomic, non-overwriting publication. A concurrent winner is equally valid.
  if ! ln "$TOOL_STAGE/audio-device-state" "$AUDIO_STATE_TOOL" 2>/dev/null; then
    [[ -x "$AUDIO_STATE_TOOL" ]] || exit 1
  fi
  rm -rf "$TOOL_STAGE"
  trap - EXIT
fi
# Run the supervisor on the host without re-running compilation/signing there.
host_command() {
  if [[ "$(uname -s)" == Linux ]]; then hostexec "$@"; else "$@"; fi
}
voiceinput_configure_target distribution
host_command test -x "$VOICEINPUT_EXE"
GUARD_COMMAND=(python3 "$SCRIPT_DIR/audio-route-guard.py"
  --state-tool "$AUDIO_STATE_TOOL" --state-dir "$AUDIO_STATE_DIR/state"
  --relaunch-app "$VOICEINPUT_APP_PATH" -- "$VOICEINPUT_EXE" --audio-route-test "$@")
tools="${AUDIO_STATE_DIR%/.cache/voiceinput-audio-route}/.local/bin"
if [[ -x "$tools/desktop-queue" ]]; then
  GUARD_COMMAND=(python3 -B "$tools/resource_policy.py" desktop-dev "VoiceInput · Audio" "${GUARD_COMMAND[@]}")
fi
if [[ "$(uname -s)" == Linux ]]; then
  exec hostexec /usr/bin/env "CODEX_THREAD_ID=${CODEX_THREAD_ID:-${CLAUDE_SESSION_ID:-}}" \
    "MAC_DESKTOP_REQUEST=${MAC_DESKTOP_REQUEST:-}" "${GUARD_COMMAND[@]}"
else
  exec "${GUARD_COMMAND[@]}"
fi
