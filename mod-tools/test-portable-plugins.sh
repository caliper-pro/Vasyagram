#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
report="$root/mod-tools/test-results"
device=""
container=""
mkdir -p "$report"
finish() {
  status=$?
  trap - EXIT
  set +e
  if [[ -n "$container" ]]; then
    for file in "$container"/Documents/plugin-runtime-*.json; do
      [[ -f "$file" ]] && cp "$file" "$report/"
    done
  fi
  if [[ "$status" != 0 && -n "$device" ]]; then
    python3 - "$device" "$report" <<'PY'
import pathlib, shutil, subprocess, sys
device, report = sys.argv[1], pathlib.Path(sys.argv[2])
with (report / 'simulator.log').open('w') as output:
    try:
        subprocess.run(['xcrun', 'simctl', 'spawn', device, 'log', 'show', '--last', '5m', '--style', 'compact', '--predicate', 'process IN {"PluginRuntimeTest", "MessageImages"} OR process CONTAINS "WebKit"'], stdout=output, stderr=subprocess.STDOUT, timeout=30)
    except (subprocess.SubprocessError, OSError) as error:
        output.write(str(error))
crashes = pathlib.Path.home() / 'Library/Logs/DiagnosticReports'
for pattern in ('PluginRuntimeTest*', 'MessageImages*'):
    for file in crashes.glob(pattern):
        if file.is_file():
            shutil.copy2(file, report / file.name)
PY
  fi
  printf 'Exit status: %s\n' "$status" > "$report/test-exit.txt"
  rm -rf "$work"
  exit "$status"
}
trap finish EXIT
echo 'Compiling and testing declarative plugin rules'
xcrun swiftc -warnings-as-errors "$root/Swiftgram/SGSimpleSettings/Sources/SGPortablePlugin.swift" "$root/mod-tools/tests/PortablePluginTests.swift" -o "$work/plugin-tests"
"$work/plugin-tests"
app="$work/PluginRuntimeTest.app"
mkdir -p "$app"
python3 - "$app/Info.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'wb') as out:
    scene = {'UIApplicationSupportsMultipleScenes': False, 'UISceneConfigurations': {'UIWindowSceneSessionRoleApplication': [{'UISceneConfigurationName': 'Tests', 'UISceneDelegateClassName': 'SGSimulatorTestSceneDelegate'}]}}
    plistlib.dump(dict(CFBundleIdentifier='org.swiftgram.plugin-runtime-tests', CFBundleExecutable='PluginRuntimeTest', CFBundleName='PluginRuntimeTest', CFBundlePackageType='APPL', CFBundleVersion='1', CFBundleShortVersionString='1.0', LSRequiresIPhoneOS=True, UILaunchScreen={}, UIApplicationSceneManifest=scene), out)
PY
sdk="$(xcrun --sdk iphonesimulator --show-sdk-path)"
echo "Compiling simulator app for $(uname -m) with SDK $sdk"
xcrun --sdk iphonesimulator swiftc -sdk "$sdk" -target "$(uname -m)-apple-ios15.0-simulator" \
  "$root/Swiftgram/SGSimpleSettings/Sources/SGPortablePlugin.swift" \
  "$root/Swiftgram/SGSettingsUI/Sources/SGPluginScriptRuntime.swift" \
  "$root/mod-tools/tests/SimulatorTestSceneDelegate.swift" \
  "$root/mod-tools/tests/PluginRuntimeTestApp.swift" -o "$app/PluginRuntimeTest"
codesign --force --sign - --timestamp=none "$app"
device="$(xcrun simctl list devices available --json | python3 -c 'import json,sys; d=json.load(sys.stdin); print(next(x["udid"] for group in d["devices"].values() for x in group if "iPhone" in x["name"]))')"
echo "Booting simulator $device"
xcrun simctl boot "$device" || true
python3 -c 'import subprocess,sys; subprocess.run(["xcrun","simctl","bootstatus",sys.argv[1],"-b"],check=True,timeout=240)' "$device"
echo 'Installing simulator app'
python3 -c 'import subprocess,sys; subprocess.run(["xcrun","simctl","install",sys.argv[1],sys.argv[2]],check=True,timeout=300)' "$device" "$app"
container="$(xcrun simctl get_app_container "$device" org.swiftgram.plugin-runtime-tests data)"
mkdir -p "$container/Documents"
rm -f "$container/Documents/plugin-runtime-result.json" "$container/Documents/plugin-runtime-progress.json"
echo 'Launching simulator app; waiting for application-generated progress and final report'
python3 -c 'import subprocess,sys; subprocess.run(["xcrun","simctl","launch",sys.argv[1],"org.swiftgram.plugin-runtime-tests"],check=True,timeout=180)' "$device"
for i in $(seq 1 180); do
  if (( i % 30 == 0 )) && [[ -s "$container/Documents/plugin-runtime-progress.json" ]]; then
    cat "$container/Documents/plugin-runtime-progress.json"
  fi
  if [[ -s "$container/Documents/plugin-runtime-result.json" ]]; then
    cat "$container/Documents/plugin-runtime-result.json"
    cp "$container/Documents/plugin-runtime-result.json" "$report/"
    python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1]))["passed"] else 1)' "$container/Documents/plugin-runtime-result.json"
    if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
      echo 'Testing PNG export and recording the preview on the same CI simulator'
      python3 "$root/mod-tools/test-message-images.py" "$device" "$report"
    fi
    exit 0
  fi
  sleep 1
done
echo 'Plugin runtime test did not produce a report' >&2
exit 1
