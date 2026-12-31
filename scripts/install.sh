#!/bin/bash
# Builds the app and puts it on a connected iPhone.
#
#   scripts/install.sh "Name of the iPhone"      (or its identifier)
#
# Needs Config/Local.xcconfig with your team, see README.md. Xcode registers the app and the phone with your Apple account
# when it signs for the first time. Entries that are already on the phone stay.
set -euo pipefail
cd "$(dirname "$0")/.."
[ -f Config/Local.xcconfig ] || { echo "Copy Config/Local.sample.xcconfig to Config/Local.xcconfig and fill it in first."; exit 1; }
[ $# = 1 ] || { echo "Say which iPhone:"; xcrun devicectl list devices; exit 1; }
[ -f App/Private/PrivateProfile.json ] || echo "There is no App/Private/PrivateProfile.json, so the first start will not offer your own values. See README.md."

list=$(mktemp); trap 'rm -f "$list"' EXIT
xcrun devicectl list devices --json-output "$list" > /dev/null
device=$(python3 - "$list" "$1" <<'PY'
import json, sys
devices = json.load(open(sys.argv[1]))["result"]["devices"]
found = [d["hardwareProperties"]["udid"] for d in devices
         if sys.argv[2] in (d["deviceProperties"].get("name"), d["hardwareProperties"].get("udid"), d["identifier"])
         and d["hardwareProperties"].get("reality") != "virtual" and d["hardwareProperties"].get("platform") == "iOS"]
print(found[0] if len(found) == 1 else "")
PY
)
[ -n "$device" ] || { echo "No single iPhone is called \"$1\"."; xcrun devicectl list devices; exit 1; }

build() { xcodebuild -project Tracker.xcodeproj -scheme Tracker -configuration Release -destination "id=$device" -derivedDataPath build/Device "$@"; }
mkdir -p build
build -allowProvisioningUpdates -allowProvisioningDeviceRegistration build > build/device.log 2>&1 || {
  if grep -q "needs to be unlocked" build/device.log; then echo "The iPhone is locked. Unlock it, keep it awake and run this again."; exit 1; fi
  grep -E "error:" build/device.log | sort -u | head -8; echo "The whole log is in build/device.log"; exit 1
}
app=build/Device/Build/Products/Release-iphoneos/Tracker.app
xcrun devicectl device install app --device "$device" "$app"
xcrun devicectl device process launch --device "$device" "$(defaults read "$PWD/$app/Info" CFBundleIdentifier)" ||
  echo "Installed. Open the app by hand: the phone is locked, or it does not trust your certificate yet (Settings, General, VPN & Device Management)."
