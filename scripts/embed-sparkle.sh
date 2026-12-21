#!/usr/bin/env bash
# Called after assembling the app and before signing its outer bundle.
set -euo pipefail
build_dir=$1
app=$2
identity=$3
# local-env defines host_exec when cross-building on the Mac.
if ! declare -F host_exec >/dev/null; then
    host_exec() { "$@"; }
fi
framework=$(find "$build_dir/artifacts" -type d -path '*/Sparkle.xcframework/macos-*/Sparkle.framework' -print -quit)
if [[ -z "$framework" ]]; then
    echo "Missing macOS Sparkle.framework in $build_dir/artifacts" >&2
    exit 1
fi
destination="$app/Contents/Frameworks/Sparkle.framework"
host_exec mkdir -p "$destination"
host_exec rsync -rlptc --delete "$framework/" "$destination/"
if [[ "$identity" != none ]]; then
    version="$destination/Versions/Current"
    for component in "$version"/XPCServices/{Downloader,Installer}.xpc "$version/Autoupdate" "$version/Updater.app" "$destination"; do
        codesign --force --options runtime --timestamp --preserve-metadata=entitlements --sign "$identity" "$component"
    done
fi
