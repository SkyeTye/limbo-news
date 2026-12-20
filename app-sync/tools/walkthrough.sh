#!/bin/bash
# Screenshots of every app screen on the iOS Simulator, using the debug-only sample data (-demo).
# Run from anywhere: ios/tools/walkthrough.sh   Output: ios/walkthrough/*.png
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=walkthrough
rm -f "$OUT"/*.png 2>/dev/null || true
mkdir -p "$OUT"
BID=$(grep -m1 "LIMBO_BUNDLE_ID = " Limbo.xcodeproj/project.pbxproj | sed "s/.*= //; s/;.*//")

DEV=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
d = json.load(sys.stdin)["devices"]
runtimes = sorted((r for r in d if "iOS" in r), reverse=True)
phones = [x for r in runtimes for x in d[r] if x["name"].startswith("iPhone") and "Duo" not in x["name"]]
pro = [x for x in phones if "Pro" in x["name"] and "Max" not in x["name"]]
pick = (pro or phones)
if pick:
    print(pick[0]["udid"])
')
[ -n "$DEV" ] || { echo "No iPhone simulator found. Install an iOS Simulator runtime in Xcode > Settings > Components."; exit 1; }
echo "Simulator: $DEV"
xcrun simctl boot "$DEV" 2>/dev/null || true
xcrun simctl bootstatus "$DEV" -b >/dev/null
open -a Simulator || true

xcodebuild -project Limbo.xcodeproj -scheme Limbo -configuration Debug -destination "id=$DEV" \
  -derivedDataPath /tmp/limbo-sim build -quiet
xcrun simctl install "$DEV" /tmp/limbo-sim/Build/Products/Debug-iphonesimulator/Limbo.app
xcrun simctl status_bar "$DEV" override --time 9:41 --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3 2>/dev/null || true

shot() { xcrun simctl io "$DEV" screenshot "$OUT/$1.png" >/dev/null 2>&1; echo "  $1"; }
launch() { xcrun simctl terminate "$DEV" "$BID" 2>/dev/null || true; sleep 0.5; xcrun simctl launch "$DEV" "$BID" "$@" >/dev/null; }
run() { local name=$1 wait=$2; shift 2; launch "$@"; sleep "$wait"; shot "$name"; }

run 01-sign-in 3
run 02-checks 4 -demo YES
run 03-paste-link 3 -demo YES -demoAdd YES
launch -demo YES -demoOpen demo-run
sleep 3; shot 04-running-a-opening
for i in 1 2 3 4 5 6; do sleep 6; shot "04-running-$(printf '%s' "bcdefg" | cut -c$i)"; done
run 05-watching 3 -demo YES -demoOpen demo-watch
run 06-verdict-top 4 -demo YES -demoOpen demo-done
run 07-verdict-bottom 4 -demo YES -demoOpen demo-done -demoScroll end
run 08-evidence-top 4 -demo YES -demoOpen demo-done -demoSide evidence
run 09-evidence-bottom 4 -demo YES -demoOpen demo-done -demoSide evidence -demoScroll end
run 10-one-source 5 -demo YES -demoOpen demo-done -demoSource E1
run 11-older-check 3 -demo YES -demoOpen demo-old
run 12-stopped 3 -demo YES -demoOpen demo-error
run 13-couldnt-open 3 -demo YES -demoOpen demo-closed
run 14-nothing-to-check 3 -demo YES -demoOpen demo-nothing
run 15-follow-up-focused 4 -demo YES -demoOpen demo-done -demoFocus YES
run 16-checks-while-running 14 -demo YES
xcrun simctl terminate "$DEV" "$BID" 2>/dev/null || true
echo "Saved $(ls "$OUT"/*.png | wc -l | tr -d ' ') screenshots in ios/$OUT"
