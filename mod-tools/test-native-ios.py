"""Exercise the player, core and widget tests on a clean ARM64 Mac CI checkout with dummy IDs."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

if os.environ.get("GITHUB_ACTIONS") != "true" or os.environ.get("RUNNER_OS") != "macOS":
    raise SystemExit("Requires an ephemeral macOS Actions runner")

subprocess.run(["xcrun", "simctl", "list", "runtimes", "available"], check=True)
subprocess.run(["xcodebuild", "-downloadComponent", "MetalToolchain"], check=True)
subprocess.run(["git", "submodule", "update", "--init", "--recursive", "--jobs", "4"], check=True)
subprocess.run([sys.executable, "mod-tools/prepare-mod-icon.py"], check=True)

config = json.loads(Path("build-system/template_minimal_development_configuration.json").read_text())
config.update(bundle_id="app.vasyagram.tests", team_id="TEST000000", api_id="1", api_hash="0" * 32)
version = json.loads(Path("versions.json").read_text())["bazel"].split(":")[0]
bazel = Path("build-input") / f"bazel-{version}-darwin-arm64"
failed = []
with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp) / "simulator.json"
    path.write_text(json.dumps(config))
    for target in ["//submodules/MediaPlayer:UniversalMediaPlayerTests", "//submodules/HLSPlayback:HLSPlaybackTests",
                   "//submodules/TelegramCore:TelegramCoreTests",
                   "//Tests/WidgetHarness:WidgetHarnessTests", "//Tests/WidgetHarness:WidgetHarnessUITests"]:
        print(f"::group::{target}")
        if target.startswith("//submodules/HLSPlayback:"):
            args = [bazel, "test", target, "--cache_test_results=no", "--test_output=errors"]
        else:
            args = [sys.executable, "-u", "build-system/Make/Make.py", "test", f"--configurationPath={path}",
                    "--xcodeManagedCodesigning", f"--target={target}"]
        result = subprocess.run(args)
        log = Path("bazel-testlogs") / target[2:].replace(":", "/") / "test.log"
        if log.exists():
            for line in log.read_text(errors="replace").splitlines():
                if any(part in line for part in ["Executed ", "Test Case ", "simulator runtime", "Test Suite 'All tests'"]):
                    print(line)
        print("::endgroup::")
        if result.returncode:
            failed.append(target)
            print(f"::error::{target} failed")
        subprocess.run(["df", "-h", "."])
if failed:
    raise SystemExit("Failing targets: " + ", ".join(failed))
