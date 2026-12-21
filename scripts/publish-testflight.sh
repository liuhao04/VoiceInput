#!/usr/bin/env bash
# Publish the current release to the existing internal TestFlight group.
set -eo pipefail
cd "$(dirname "$0")/.."
root=$PWD
set -a
if [[ -f scripts/local-env.sh ]]; then source scripts/local-env.sh; fi
set +a
set -u
config=${VOICEINPUT_TESTFLIGHT_CONFIG:-${MAC_HOME:-$HOME}/.cache/voiceinput-testflight}
version=$(python3 -c 'import plistlib;print(plistlib.load(open("Info.plist","rb"))["CFBundleShortVersionString"])')
build=$(python3 -c 'import plistlib;print(plistlib.load(open("Info.plist","rb"))["CFBundleVersion"])')
group=$(cat "$config/group-id")
status() { python3 scripts/testflight-group.py "$version" "$build" "$group" "$1"; }
# The host serializes native builds. Retry only a resource-lock refusal.
run_xcodebuild() {
    local log=$1 n
    shift
    for ((n=0; n<240; n++)); do
        if xcodebuild "$@" >"$log" 2>&1; then return 0; fi
        if ! grep -q 'mac-resource-guard: 已有构建、测试或清理任务运行' "$log"; then
            tail -15 "$log"
            return 1
        fi
        if ((n == 0)); then echo "正在等待 Mac 构建锁…"; fi
        sleep 3
    done
    tail -5 "$log"
    return 1
}
state=$(status check)
if [[ $state == MISSING ]]; then
    run=$(mktemp -d "$config/build-$build.XXXXXX")
    python3 - "$config" "$run" "$root" <<'PY'
import json, plistlib, sys
from pathlib import Path
config, run, root = map(Path, sys.argv[1:])
project = json.loads((config / "project.json").read_text())
target = project["targets"]["VoiceInput"]
target["sources"] = [str(root / "Sources/VoiceInput"), {"path": str(root / "Assets/AppIcon.icns"), "buildPhase": "resources"}]
# macOS reads this manifest only when creating the sandbox container.
target["sources"].append({"path": str(root / "Assets/container-migration.plist"), "buildPhase": "resources"})
target["settings"]["base"]["INFOPLIST_FILE"] = str(run / "Info.plist")
target["settings"]["base"]["CODE_SIGN_ENTITLEMENTS"] = str(config / "TestFlight.entitlements")
(run / "project.json").write_text(json.dumps(project))
info = plistlib.loads((root / "Info.plist").read_bytes())
# System TLS only, matching the existing internal release declaration.
info["ITSAppUsesNonExemptEncryption"] = False
info["LSApplicationCategoryType"] = "public.app-category.productivity"
(run / "Info.plist").write_bytes(plistlib.dumps(info))
PY
    xcodegen generate --spec "$run/project.json" --project "$run"
    auth=(-allowProvisioningUpdates -authenticationKeyPath "$NOTARIZE_API_KEY_PATH" -authenticationKeyID "$NOTARIZE_API_KEY_ID" -authenticationKeyIssuerID "$NOTARIZE_API_ISSUER_ID")
    archive="$run/VoiceInput.xcarchive"
    run_xcodebuild "$run/archive.log" -project "$run/VoiceInput.xcodeproj" -scheme VoiceInput -configuration Release -destination generic/platform=macOS -archivePath "$archive" "${auth[@]}" archive
    python3 - "$archive/Products/Applications/VoiceInput.app/Contents/Resources/container-migration.plist" <<'PYTHON'
import plistlib, sys
with open(sys.argv[1], "rb") as manifest:
    folder = "${ApplicationSupport}/VoiceInput/"
    if plistlib.load(manifest) != {"Move": [[folder + "testflight-import.json", folder + "credentials.json"]]}:
        sys.exit("Unexpected sandbox migration manifest")
PYTHON
    run_xcodebuild "$run/upload.log" -exportArchive -archivePath "$archive" -exportOptionsPlist "$config/Upload.plist" -exportPath "$run/export" "${auth[@]}"
fi
for ((attempt=0; attempt<60; attempt++)); do
    [[ $state != READY ]] || { echo "TestFlight $version (build $build): internal group ready"; exit 0; }
    state=$(status assign)
    echo "TestFlight $version (build $build): $state"
    [[ $state == READY ]] || sleep 15
done
[[ $state == READY ]]
