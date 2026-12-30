#!/bin/bash
# Launch the app on a clean synthetic phone. No Apple account or signing key.
set -euo pipefail
tmp="${RUNNER_TEMP:-$(mktemp -d)}"
mkdir -p "$tmp/Previews"
device=$(python3 - <<'PY'
import subprocess,json
def available(kind):
    out=subprocess.check_output(['xcrun','simctl','list',kind,'--json'])
    return json.loads(out)[kind]
runtimes=sorted([r for r in available('runtimes') if '.iOS-' in r['identifier'] and r['isAvailable'] and int(r['version'].split('.')[0]) >=26], key=lambda r:tuple(map(int,r['version'].split('.'))),reverse=True)
types=available('devicetypes')
for r in runtimes:
    for name in ['iPhone 16 Pro','iPhone 17 Pro','iPhone 16','iPhone 15 Pro','iPhone 17','iPhone SE (3rd generation)']:
        t=next((t for t in types if t['name']==name),None)
        if not t: continue
        attempt=subprocess.run(['xcrun','simctl','create','App smoke test',t['identifier'],r['identifier']],capture_output=True,text=True)
        if not attempt.returncode:
            print(attempt.stdout.strip())
            raise SystemExit
raise SystemExit("No compatible iOS 26+ simulator runtime")
PY
)
cleanup() {
    xcrun simctl shutdown "$device" || true
    xcrun simctl delete "$device" || true
}
trap cleanup EXIT
xcrun simctl boot "$device"
xcodebuild -quiet -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
    -destination "platform=iOS Simulator,id=$device" -derivedDataPath "$tmp/PreviewData" \
    COMPILER_INDEX_STORE_ENABLE=NO ONLY_ACTIVE_ARCH=YES build
xcrun simctl bootstatus "$device" -b
apps=("$tmp"/PreviewData/Build/Products/Release-iphonesimulator/*.app)
test "${#apps[@]}" -eq 1
xcrun simctl install "$device" "${apps[0]}"
xcrun simctl ui "$device" appearance light
xcrun simctl status_bar "$device" override --time '9:41' --batteryState charged --batteryLevel 100 || true
launch=$(xcrun simctl launch "$device" "$BUNDLE_ID")
pid="${launch##* }"
echo "$launch"
check_screen() {
    local capture="$tmp/Previews/${SCHEME}-$1.png"
    sleep "$2"
    ps -p "$pid" -o pid,comm
    xcrun simctl io "$device" screenshot "$capture"
    test -s "$capture"
}
check_screen light 5
xcrun simctl ui "$device" appearance dark
xcrun simctl ui "$device" content_size extra-extra-large
check_screen dark 3
echo 'PASS simulator launch and appearance changes'
