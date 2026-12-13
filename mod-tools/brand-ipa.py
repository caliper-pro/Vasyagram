"""Set the install identity in the IPA that will be signed by the user's signing tool."""
import argparse
import os
import plistlib
import re
import zipfile
from pathlib import Path, PurePosixPath

BUNDLE_ID = "app.vasyagram.ios"
APP_NAME = "Vasyagram"
CUSTOM_ICONS = ("VasyagramIcon1", "VasyagramIcon2", "VasyagramIcon3")
ICON_DIRECTORY = Path(__file__).resolve().parent / "app-icons"


def brand(source: Path, destination: Path, build_number=None, commit=None):
    if build_number is not None and not re.fullmatch(r"[1-9][0-9]*", str(build_number)):
        raise ValueError("Build number must be a positive integer")
    with zipfile.ZipFile(source) as archive:
        mains = [name for name in archive.namelist() if re.fullmatch(r"Payload/[^/]+\.app/Info.plist", name)]
        if len(mains) != 1:
            raise ValueError("Expected exactly one main application")
        main = mains[0]
        old_id = plistlib.loads(archive.read(main))["CFBundleIdentifier"]
        app_root = str(PurePosixPath(main).parent) + "/"

        def rewrite(value):
            if isinstance(value, dict):
                return {key: rewrite(item) for key, item in value.items()}
            if isinstance(value, list):
                return [rewrite(item) for item in value]
            if isinstance(value, str):
                for prefix in (old_id, "group." + old_id):
                    if value == prefix or value.startswith(prefix + "."):
                        return value.replace(old_id, BUNDLE_ID, 1)
            return value

        destination.parent.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(destination, "w", compression=zipfile.ZIP_DEFLATED) as output:
            for info in archive.infolist():
                data = archive.read(info)
                if info.filename.startswith(app_root) and info.filename.endswith("/Info.plist"):
                    plist = rewrite(plistlib.loads(data))
                    bundle = str(PurePosixPath(info.filename).parent)
                    if build_number is not None and bundle.endswith((".app", ".appex")):
                        # Keep all installable bundles in sync without changing
                        # Bazel's global configuration on every CI attempt.
                        plist["CFBundleVersion"] = str(build_number)
                    if info.filename == main:
                        if build_number is not None:
                            plist["SGModBuildNumber"] = str(build_number)
                        if commit:
                            plist["SGModCommit"] = str(commit)
                        plist["CFBundleDisplayName"] = APP_NAME
                        plist["CFBundleName"] = APP_NAME
                        for key in ("CFBundleIcons", "CFBundleIcons~ipad"):
                            icons = plist.setdefault(key, {})
                            alternatives = icons.setdefault("CFBundleAlternateIcons", {})
                            for name in CUSTOM_ICONS:
                                files = [name + "-60"]
                                if key.endswith("~ipad"):
                                    files += [name + "-76", name + "-83.5"]
                                alternatives[name] = {"CFBundleIconFiles": files, "UIPrerenderedIcon": True}
                    data = plistlib.dumps(plist, fmt=plistlib.FMT_BINARY)
                elif info.filename.startswith(app_root) and info.filename.endswith(".lproj/InfoPlist.strings"):
                    try:
                        plist = plistlib.loads(data)
                    except plistlib.InvalidFileException:
                        # Source-format strings are normally compiled by Xcode.
                        text = data.decode("utf-8-sig")
                        text = re.sub(r'("CFBundle(?:DisplayName|Name)"\s*=\s*)"[^"]*"', r'\1"' + APP_NAME + '"', text)
                        data = text.encode("utf-8")
                    else:
                        for key in ("CFBundleDisplayName", "CFBundleName"):
                            if key in plist:
                                plist[key] = APP_NAME
                        data = plistlib.dumps(plist, fmt=plistlib.FMT_BINARY)
                output.writestr(info, data)
            # Loose alternate PNG icons are embedded before the user re-signs
            # the IPA. Preserve the compiled primary icon and existing variants.
            for name in CUSTOM_ICONS:
                for suffix in ("60@2x", "60@3x", "76", "76@2x", "83.5@2x"):
                    filename = name + "-" + suffix + ".png"
                    output.write(ICON_DIRECTORY / filename, app_root + filename)
    with zipfile.ZipFile(destination) as archive:
        assert archive.testzip() is None
        plist = plistlib.loads(archive.read(main))
        assert plist["CFBundleIdentifier"] == BUNDLE_ID
        assert plist["CFBundleDisplayName"] == APP_NAME
    print(f"Prepared {APP_NAME}: {BUNDLE_ID}. The IPA requires a new signature.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    parser.add_argument("--build-number", default=os.environ.get("GITHUB_RUN_NUMBER"))
    parser.add_argument("--commit", default=os.environ.get("GITHUB_SHA"))
    args = parser.parse_args()
    brand(args.source, args.destination, build_number=args.build_number, commit=args.commit)
