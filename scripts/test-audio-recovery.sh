#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR/.."
if [[ "$(uname -s)" == Linux ]]; then
  CACHE="/Users/${USER}/.cache/voiceinput-audio-tests"
else
  CACHE="$HOME/.cache/voiceinput-audio-tests"
fi
mkdir -p "$CACHE"
# Some hosts require Developer ID for newly generated command-line executables.
# Opt in with the same stable identity used by the app; never use ad-hoc signing.
sign_test_binary() {
  if [[ -n "${VOICEINPUT_TEST_SIGNING_IDENTITY:-}" ]]; then
    [[ "$VOICEINPUT_TEST_SIGNING_IDENTITY" != - ]] || return 1
    codesign --force --options runtime --sign "$VOICEINPUT_TEST_SIGNING_IDENTITY" "$1"
  fi
}
swiftc -D AUDIO_CAPTURE_TESTING Sources/VoiceInput/AudioCapture.swift \
  scripts/tests/audio-recovery-tests.swift -o "$CACHE/audio-recovery-tests"
sign_test_binary "$CACHE/audio-recovery-tests"
if [[ "$(uname -s)" == Linux ]]; then
  hostexec "$CACHE/audio-recovery-tests"
else
  "$CACHE/audio-recovery-tests"
fi
python3 -m unittest discover -s scripts/tests -p 'test_audio_route_*.py'
# Optional negative controls: each deliberate regression must make the suite fail.
if [[ "${1:-}" == --mutation-check ]]; then
  MUTATION_DIR=$(mktemp -d "$CACHE/mutations.XXXXXX")
  trap 'rm -rf "$MUTATION_DIR"' EXIT
  for mutation in retries heartbeat; do
    python3 - "$mutation" "$MUTATION_DIR/AudioCapture.swift" <<'PY'
from pathlib import Path
import sys
source=Path('Sources/VoiceInput/AudioCapture.swift').read_text()
if sys.argv[1]=='retries':
    old='guard recoveryAttempts < 3 else {'
    new='guard recoveryAttempts < 30 else {'
else:
    old='if convert(buffer, using: converter, callback: callback) {'
    new='if convert(buffer, using: converter, callback: callback) || true {'
assert source.count(old)==1
Path(sys.argv[2]).write_text(source.replace(old,new))
PY
    swiftc -D AUDIO_CAPTURE_TESTING "$MUTATION_DIR/AudioCapture.swift" \
      scripts/tests/audio-recovery-tests.swift -o "$MUTATION_DIR/test"
    sign_test_binary "$MUTATION_DIR/test"
    set +e
    if [[ "$(uname -s)" == Linux ]]; then
      # Keep the SSH transport successful; record the deliberately failing child
      # status on the host, separately from bridge/connection failures.
      hostexec /bin/bash -c '"$1" > "$2" 2>&1; code=$?; printf "%s\n" "$code" > "$3"' \
        _ "$MUTATION_DIR/test" "$MUTATION_DIR/result" "$MUTATION_DIR/status"
      transport=$?
      if [[ "$transport" -ne 0 ]]; then
        echo "Mutation $mutation transport failed: $transport" >&2
        exit "$transport"
      fi
      result=$(cat "$MUTATION_DIR/status")
    else
      "$MUTATION_DIR/test" > "$MUTATION_DIR/result" 2>&1
      result=$?
    fi
    set -e
    cat "$MUTATION_DIR/result"
    if [[ "$result" -ne 1 ]] || ! grep -q '^FAIL:' "$MUTATION_DIR/result"; then
      echo "Mutation $mutation was not rejected by an assertion" >&2
      exit 1
    fi
    echo "PASS: rejected $mutation regression"
  done
fi
