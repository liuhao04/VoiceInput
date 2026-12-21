#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
cache="/Users/$USER/.cache/voiceinput-regression"
mkdir -p "$cache"
package=$(mktemp -d "$cache/handshake.XXXXXX")
trap 'rm -rf "$package"' EXIT
mkdir -p "$package/Sources/ASRFixture" "$package/Tests/HandshakeTests"
cp scripts/asr-connection-regression/Package.swift "$package/"
cp Sources/VoiceInput/{VolcanoASR,Gzip}.swift scripts/asr-connection-regression/Fixture.swift "$package/Sources/ASRFixture/"
cp scripts/asr-connection-regression/HandshakeTests.swift "$package/Tests/HandshakeTests/"
swift test --package-path "$package"
