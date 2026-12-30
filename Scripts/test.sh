#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swiftc -swift-version 5 -module-cache-path "$tmp/modules" Core/Survey.swift Tests/Offline.swift -o "$tmp/offline-tests"
"$tmp/offline-tests"
python3 - <<'PY'
from pathlib import Path
from plistlib import loads
info = loads(Path("Host/Info.plist").read_bytes())
assert info["NSLocalNetworkUsageDescription"]
assert info["ITSAppUsesNonExemptEncryption"] is False
assert info["CFBundleVersion"] == "$(CURRENT_PROJECT_VERSION)"
assert not loads(Path("Host/PrivacyInfo.xcprivacy").read_bytes())["NSPrivacyTracking"]
project = Path("WiFiSurveyor.xcodeproj/project.pbxproj").read_text()
assert "org.pinney.WiFiSurveyor" in project and "CODE_SIGN_ENTITLEMENTS" not in project
code = Path("Host/Measurement.swift").read_text()
assert "parameters.requiredInterfaceType = .wifi" in code and "parameters.requiredInterface = interface" in code
assert "localInterface(monitor.currentPath)" in code
assert "connection.send(" not in code and "NWBrowser" not in code
print("PASS privacy, project and Wi-Fi transport source checks")
PY
