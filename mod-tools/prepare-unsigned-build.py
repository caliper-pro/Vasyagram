"""Adapt pinned rules_apple profile embedding to its existing unsigned feature.

Run only for the CI IPA that is re-signed after download. Signed device builds
keep the upstream profile requirement and all profile validation unchanged.
"""
import argparse
import hashlib
from pathlib import Path

ORIGINAL_SHA256 = "b6776b1c10a2c965f01259dd95ebe1b045afc5e22b3446b8ae81d44f11c3a7da"
PATCHED_SHA256 = "a666a8c1ee7d67f6c6f64e8e64cc247d4047634cf843637d82ce323f19f217a5"
MARKER = (
    "    if platform_prerequisites.platform.is_device:\n"
    "        processor_partials.append(\n"
    "            partials.provisioning_profile_partial("
)
REPLACEMENT = MARKER.replace(
    "is_device:", 'is_device and "disable_legacy_signing" not in features:'
)


def adapt(source: str) -> str:
    digest = hashlib.sha256(source.encode("utf-8")).hexdigest()
    if digest == PATCHED_SHA256:
        return source
    if digest != ORIGINAL_SHA256 or source.count(MARKER) != 6:
        raise ValueError("Unrecognized rules_apple ios_rules.bzl; review the unsigned-profile compatibility patch for the new dependency.")
    result = source.replace(MARKER, REPLACEMENT)
    if hashlib.sha256(result.encode("utf-8")).hexdigest() != PATCHED_SHA256:
        raise ValueError("Unsigned-profile patch verification failed")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Validate the pinned patch without changing dependency files")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    path = root / "build-system/bazel-rules/rules_apple/apple/internal/ios_rules.bzl"
    source = path.read_text(encoding="utf-8")
    result = adapt(source)
    if not args.check and source != result:
        with path.open("w", encoding="utf-8", newline="\n") as output:
            output.write(result)
    print("Unsigned iOS profile embedding compatibility: 6 device-rule guards verified" + (" (check only)" if args.check else ""))


if __name__ == "__main__":
    main()
