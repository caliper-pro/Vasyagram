#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
xcrun swiftc -warnings-as-errors "$root/Swiftgram/SGSimpleSettings/Sources/SGPortablePlugin.swift" "$root/mod-tools/tests/PortablePluginTests.swift" -o "$work/plugin-tests"
"$work/plugin-tests"
app="$work/PluginRuntimeTest.app"
mkdir -p "$app"
python3 - "$app/Info.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'wb') as out:
    plistlib.dump(dict(CFBundleIdentifier='org.swiftgram.plugin-runtime-tests', CFBundleExecutable='PluginRuntimeTest', CFBundleName='PluginRuntimeTest', CFBundlePackageType='APPL', CFBundleVersion='1', CFBundleShortVersionString='1.0', LSRequiresIPhoneOS=True, UILaunchScreen={}), out)
PY
sdk="$(xcrun --sdk iphonesimulator --show-sdk-path)"
xcrun --sdk iphonesimulator swiftc -sdk "$sdk" -target "$(uname -m)-apple-ios15.0-simulator" \
  "$root/Swiftgram/SGSimpleSettings/Sources/SGPortablePlugin.swift" \
  "$root/Swiftgram/SGSettingsUI/Sources/SGPluginScriptRuntime.swift" \
  "$root/mod-tools/tests/PluginRuntimeTestApp.swift" -o "$app/PluginRuntimeTest"
codesign --force --sign - --timestamp=none "$app"
device="$(xcrun simctl list devices available --json | python3 -c 'import json,sys; d=json.load(sys.stdin); print(next(x["udid"] for group in d["devices"].values() for x in group if "iPhone" in x["name"]))')"
xcrun simctl boot "$device" || true
python3 -c 'import subprocess,sys; subprocess.run(["xcrun","simctl","bootstatus",sys.argv[1],"-b"],check=True,timeout=240)' "$device"
xcrun simctl install "$device" "$app"
container="$(xcrun simctl get_app_container "$device" org.swiftgram.plugin-runtime-tests data)"
rm -f "$container/Documents/plugin-runtime-result.json"
python3 -c 'import subprocess,sys; subprocess.run(["xcrun","simctl","launch",sys.argv[1],"org.swiftgram.plugin-runtime-tests"],check=True,timeout=90)' "$device"
for i in $(seq 1 180); do
  if [[ -s "$container/Documents/plugin-runtime-result.json" ]]; then
    cat "$container/Documents/plugin-runtime-result.json"
    mkdir -p "$root/mod-tools/test-results"
    cp "$container/Documents/plugin-runtime-result.json" "$root/mod-tools/test-results/"
    python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1]))["passed"] else 1)' "$container/Documents/plugin-runtime-result.json"
    exit 0
  fi
  sleep 1
done
echo 'Plugin runtime test did not produce a report' >&2
exit 1
