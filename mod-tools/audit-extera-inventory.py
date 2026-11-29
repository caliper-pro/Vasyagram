"""Audit inventory coverage against the pinned source, without compiling or accessing the network."""
import argparse
import collections
import json
import re
import subprocess
from pathlib import Path

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--reference", type=Path, default=root.parent / "exteraGram-reference")
args = parser.parse_args()
inventory = json.loads((root / "mod-tools/extera-feature-inventory.json").read_text(encoding="utf-8"))
source = "TMessagesProj/src/main/java/com/exteragram/messenger/ExteraConfig.kt"
result = subprocess.run(
    ["git", "show", f"{inventory['extera_commit']}:{source}"],
    cwd=args.reference, capture_output=True, text=True, encoding="utf-8",
)
if result.returncode:
    raise SystemExit("Cannot read pinned exteraGram source: " + result.stderr.strip())
declared = dict(re.findall(r"^var\s+(\w+)\s+by\s+(\w+Pref)\s*\(", result.stdout, re.MULTILINE))
features = inventory["features"]
recorded = {item["android_key"]: item for item in features}
errors = []
if len(recorded) != len(features):
    errors.append("Duplicate Android preference keys")
if set(declared) != set(recorded):
    errors.append(f"Missing keys: {sorted(set(declared) - set(recorded))}")
    errors.append(f"Unknown keys: {sorted(set(recorded) - set(declared))}")
for key, item in recorded.items():
    if item["android_type"] != declared.get(key):
        errors.append(f"Preference type mismatch: {key}")
    if not item.get("ios_detail"):
        errors.append(f"Missing implementation detail: {key}")
    if item["status"] == "excluded" and not item.get("exclusion_reason"):
        errors.append(f"Exclusion without a technical reason: {key}")
    for path in item.get("implementation_paths", []):
        if not (root / path).is_file():
            errors.append(f"Missing implementation file for {key}: {path}")
report = {
    "pinned_commit": inventory["extera_commit"],
    "config_preference_count": len(declared),
    "statuses": dict(collections.Counter(item["status"] for item in features)),
    "additional_subsystems_pending": [item["id"] for item in inventory.get("additional_subsystems", []) if item["status"] != "complete"],
    "errors": errors,
    "passed": not errors,
    "meaning": "Source inventory consistency only; does not prove feature parity, Swift compilation, or iOS runtime behavior.",
}
print(json.dumps(report, indent=2, ensure_ascii=False))
raise SystemExit(1 if errors else 0)
