#!/bin/bash
# A few screenshots for one round (Simulator, demo data): Checks, Account, a finished check's top.
# Run: bash ios/tools/quick-shots.sh   Output: ios/walkthrough/*.png
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=walkthrough; mkdir -p "$OUT"; rm -f "$OUT"/q-*.png 2>/dev/null || true
BID=$(grep -m1 "LIMBO_BUNDLE_ID = " Limbo.xcodeproj/project.pbxproj | sed "s/.*= //; s/;.*//")
DEV=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
d = json.load(sys.stdin)["devices"]
runtimes = sorted((r for r in d if "iOS" in r), reverse=True)
phones = [x for r in runtimes for x in d[r] if x["name"].startswith("iPhone") and "Duo" not in x["name"]]
pro = [x for x in phones if "Pro" in x["name"] and "Max" not in x["name"]]
pick = (pro or phones)
if pick: print(pick[0]["udid"])
')
xcrun simctl boot "$DEV" 2>/dev/null || true
xcrun simctl bootstatus "$DEV" -b >/dev/null
xcodebuild -project Limbo.xcodeproj -scheme Limbo -configuration Debug -destination "id=$DEV" -derivedDataPath /tmp/limbo-sim build -quiet
xcrun simctl install "$DEV" /tmp/limbo-sim/Build/Products/Debug-iphonesimulator/Limbo.app
xcrun simctl status_bar "$DEV" override --time 9:41 --batteryState charged --batteryLevel 100 2>/dev/null || true
run() { local name=$1 wait=$2; shift 2; xcrun simctl terminate "$DEV" "$BID" 2>/dev/null || true; sleep 0.5
        xcrun simctl launch "$DEV" "$BID" "$@" >/dev/null; sleep "$wait"; xcrun simctl io "$DEV" screenshot "$OUT/$name.png" >/dev/null 2>&1; echo "  $name"; }
run q-checks 4 -demo YES -demoPage Checks
run q-account 4 -demo YES -demoPage Account
run q-verdict 5 -demo YES -demoOpen demo-done
xcrun simctl terminate "$DEV" "$BID" 2>/dev/null || true
