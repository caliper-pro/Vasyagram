"""Exercise the player, core and widget tests on a clean ARM64 Mac CI checkout with dummy IDs."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile


def download_bazel(directory):
    version, digest = json.loads(Path("versions.json").read_text())["bazel"].split(":")
    binary = directory / f"bazel-{version}-darwin-arm64"
    for base in (f"https://releases.bazel.build/{version}/release",
                 f"https://github.com/bazelbuild/bazel/releases/download/{version}"):
        result = subprocess.run(["curl", "--fail", "--location", "--silent", "--show-error", "--retry", "3",
                                 "--connect-timeout", "20", "--max-time", "180", "--output", binary, f"{base}/{binary.name}"])
        if result.returncode:
            continue
        if hashlib.sha256(binary.read_bytes()).hexdigest() != digest:
            print(f"::warning::SHA-256 mismatch for {binary.name} from {base}")
            continue
        binary.chmod(0o755)
        print(f"Verified {binary.name} against versions.json ({digest})")
        return binary
    raise SystemExit(f"Could not download {binary.name} matching versions.json")


required_suites = {
    "//submodules/TelegramCore:TelegramCoreTests": [
        f"submodules/TelegramCore/Tests/{suite}.swift"
        for suite in ("FeedEntryGroupingTests", "FeedReadStateTests", "LocalChannelsFeedContextTests", "LocalFeedHistoryFillTests")
    ],
    "//submodules/TelegramUI/Components/News/NewsFeedSupport:NewsFeedSupportTests": [
        "submodules/TelegramUI/Components/News/NewsFeedSupport/Tests/NewsLocalFeedPagingTests.swift"
    ],
    "//submodules/Postbox:PostboxTests": ["submodules/Postbox/Tests/MessageHistoryViewHoleTests.swift"],
    "//Tests/WidgetHarness:WidgetHarnessUITests": ["Tests/WidgetHarness/UITests/WidgetHarnessUITests.swift"],
}


def check_required_tests(target, log):
    # XCTest can return success after discovering zero cases or relaunching after a crash.
    passed = True
    for path in required_suites.get(target, ()):
        suite = Path(path).stem
        source = Path(path).read_text()
        expected = set(re.findall(r"\bfunc (test\w+)\(", source))
        completed = set(re.findall(rf"\b{suite} (test\w+)\]' passed", log))
        print(f"{suite} passed {len(expected & completed)}/{len(expected)} cases")
        if not expected or expected - completed:
            print(f"::error::{suite} missing passing results for {sorted(expected - completed)}")
            passed = False
    return passed


if os.environ.get("GITHUB_ACTIONS") != "true" or os.environ.get("RUNNER_OS") != "macOS":
    raise SystemExit("Requires an ephemeral macOS Actions runner")

subprocess.run(["xcrun", "simctl", "list", "runtimes", "available"], check=True)
subprocess.run(["xcodebuild", "-downloadComponent", "MetalToolchain"], check=True)
subprocess.run(["git", "submodule", "update", "--init", "--recursive", "--jobs", "4"], check=True)
subprocess.run([sys.executable, "mod-tools/prepare-mod-icon.py"], check=True)

config = json.loads(Path("build-system/template_minimal_development_configuration.json").read_text())
config.update(bundle_id="app.vasyagram.tests", team_id="TEST000000", api_id="1", api_hash="0" * 32)
failed = []
with tempfile.TemporaryDirectory() as tmp:
    bazel = download_bazel(Path(tmp))
    path = Path(tmp) / "simulator.json"
    path.write_text(json.dumps(config))
    for target in ["//submodules/TelegramCore:TelegramCoreTests", "//submodules/Postbox:PostboxTests",
                   "//submodules/TelegramUI/Components/News/NewsFeedSupport:NewsFeedSupportTests",
                   "//submodules/MediaPlayer:UniversalMediaPlayerTests", "//submodules/HLSPlayback:HLSPlaybackTests",
                   "//Tests/WidgetHarness:WidgetHarnessTests", "//Tests/WidgetHarness:WidgetHarnessUITests"]:
        print(f"::group::{target}")
        if target.startswith("//submodules/HLSPlayback:"):
            args = [bazel, "test", target, "--cache_test_results=no", "--test_output=errors"]
        else:
            args = [sys.executable, "-u", "build-system/Make/Make.py", f"--bazel={bazel}", "test", f"--configurationPath={path}",
                    "--xcodeManagedCodesigning", f"--target={target}"]
        result = subprocess.run(args)
        log = Path("bazel-testlogs") / target[2:].replace(":", "/") / "test.log"
        output = log.read_text(errors="replace") if log.exists() else ""
        for line in output.splitlines():
            if any(part in line for part in ["Executed ", "Test Case ", "simulator runtime", "Test Suite 'All tests'"]):
                print(line)
        ran_tests = bool(re.search(r"Executed [1-9]\d* tests?\b", output))
        ran_tests = check_required_tests(target, output) and ran_tests
        print("::endgroup::")
        if result.returncode or not ran_tests:
            failed.append(target)
            print(f"::error::{target} failed")
        subprocess.run(["df", "-h", "."])
if failed:
    raise SystemExit("Failing targets: " + ", ".join(failed))
