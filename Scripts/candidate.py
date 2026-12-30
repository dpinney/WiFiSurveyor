"""Choose a release Xcode or prepare a device archive for independent signing."""
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile


def require(ok, reason):
    if not ok:
        raise SystemExit(reason)


def read_plist(file):
    return plistlib.loads(file.read_bytes())


def select_xcode():
    choices = {}
    for path in Path("/Applications").glob("Xcode*.app"):
        app = path.resolve()
        if re.search(r"beta|preview|[_ .-]rc", app.name, re.I):
            continue
        dev = app / "Contents/Developer"
        if not (dev / "usr/bin/xcodebuild").is_file() or dev in choices:
            continue
        version = read_plist(app / "Contents/Info.plist")["CFBundleShortVersionString"]
        if re.fullmatch(r"\d+(?:\.\d+)*", version):
            choices[dev] = tuple(map(int, version.split(".")))
    for dev in sorted(choices, key=choices.get, reverse=True):
        probe = subprocess.run(["xcrun", "--sdk", "iphoneos", "--show-sdk-version"],
                               env=dict(os.environ, DEVELOPER_DIR=str(dev)),
                               capture_output=True, text=True)
        if probe.returncode == 0 and re.fullmatch(r"\d+(?:\.\d+)*", probe.stdout.strip()):
            print("Selected", dev, "with iOS SDK", probe.stdout.strip())
            with open(os.environ["GITHUB_ENV"], "a") as env:
                print("DEVELOPER_DIR=" + str(dev), file=env)
            return
    raise SystemExit("No release Xcode with an iPhoneOS SDK is installed")


def prepare():
    team = os.environ.get("APPLE_TEAM_ID", "")
    require(not team or re.fullmatch(r"[A-Z0-9]{10}", team), "Invalid Apple team")
    group = os.environ.get("APP_GROUP", "")
    require(not group or re.fullmatch(r"group\.[A-Za-z0-9.-]+", group), "Invalid app group")
    bundle, ext_id = os.environ["BUNDLE_ID"], os.environ.get("EXTENSION_ID", "")
    require(not ext_id or ext_id.startswith(bundle + "."), "Invalid extension identifier")
    version = os.environ["GITHUB_RUN_NUMBER"] + "." + os.environ["GITHUB_RUN_ATTEMPT"]
    root = Path(os.environ["RUNNER_TEMP"]) / "Candidate.xcarchive"
    require(not any(p.is_symlink() for p in root.rglob("*")), "Symlink in archive")
    props = read_plist(root / "Info.plist")["ApplicationProperties"]
    apps = list((root / "Products/Applications").iterdir())
    require(len(apps) == 1 and apps[0].suffix == ".app", "Expected one application")
    app = apps[0]
    require(props["ApplicationPath"] == "Applications/" + app.name
            and props["CFBundleIdentifier"] == bundle
            and (not team or props.get("Team", "") in ("", team)),
            "Archive identity mismatch")
    require((app / "Assets.car").is_file(), "Missing compiled app assets")
    extensions = list(app.rglob("*.appex"))
    require(len(extensions) == int(bool(ext_id)), "Unexpected extension count")
    require(not any(app.rglob("*.app")), "Unexpected nested app")
    app_info = read_plist(app / "Info.plist")
    require(app_info.get("CFBundleIcons", {}).get("CFBundlePrimaryIcon", {}).get("CFBundleIconName"),
            "Missing primary app icon")
    # Seal the extension first. The app's signature covers its embedded code.
    for path in extensions + [app]:
        info = read_plist(path / "Info.plist")
        expected = bundle if path == app else ext_id
        require(info["CFBundleIdentifier"] == expected, "Unexpected ID: " + path.name)
        require(info["CFBundleVersion"] == version, "Build number mismatch: " + path.name)
        require(info["CFBundleShortVersionString"] == app_info["CFBundleShortVersionString"],
                "Marketing version mismatch: " + path.name)
        require(info["CFBundleSupportedPlatforms"] == ["iPhoneOS"], "Expected an iPhone archive")
        archs = subprocess.check_output(["lipo", "-archs", path / info["CFBundleExecutable"]], text=True).split()
        require("arm64" in archs, "Missing arm64 slice: " + path.name)
        print("Verified", expected, version)
        if not team:
            continue
        entitlements = {"application-identifier": team + "." + expected,
                        "com.apple.developer.team-identifier": team}
        if group:
            entitlements["com.apple.security.application-groups"] = [group]
        with tempfile.TemporaryDirectory() as temporary:
            permissions = Path(temporary) / "permissions.plist"
            permissions.write_bytes(plistlib.dumps(entitlements))
            subprocess.run(["codesign", "--force", "--sign", "-", "--timestamp=none",
                            "--entitlements", permissions, path], check=True)
        subprocess.run(["codesign", "--verify", "--strict", path], check=True)
        actual = subprocess.check_output(["codesign", "-d", "--entitlements", ":-", path])
        require(plistlib.loads(actual) == entitlements, "Signature mismatch: " + path.name)
    if not team:
        print("::warning::Unsigned check only. To produce a candidate, set APPLE_TEAM_ID "
              "as a repository variable or dispatch on main with the team_id input.")


if __name__ == "__main__":
    {"select": select_xcode, "prepare": prepare}[sys.argv[1]]()
