#!/bin/bash
# Offline regression. Never call --live or install a launch agent.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/gpt-assistant-tests.XXXXXXXX")
echo "Isolated test results: $work"
python3 scripts/make-demo-assets.py "$work/assets"
awk '/^let iso = /{exit} {print}' Sources/RemielleUsage.swift > "$work/Models.swift"
xcrun swiftc -swift-version 5 "$work/Models.swift" Sources/LiveQuota.swift Tests/QuotaTests.swift -o "$work/quota"
xcrun swiftc -swift-version 5 Sources/CardPresentation.swift Tests/CardPresentationTests.swift -o "$work/card-presentation"
"$work/card-presentation"
"$work/quota"
xcrun swiftc -swift-version 5 Sources/Motion.swift Tests/MotionTests.swift -o "$work/motion"
"$work/motion" "$work/assets/remielle/timing.json"
xcrun swiftc -swift-version 5 Sources/Motion.swift Tests/SessionSafetyTests.swift -o "$work/sessions"
"$work/sessions"
xcrun swiftc -swift-version 5 Sources/HeadArea.swift Tests/AlphaTests.swift -o "$work/alpha"
"$work/alpha"
if [[ ! -d build/demo/RemielleUsage.app ]]; then bash scripts/build.sh; fi
/usr/bin/codesign --verify --strict build/demo/RemielleUsage.app
mkdir "$work/ui"
build/demo/RemielleUsage.app/Contents/MacOS/RemielleUsage --test "$work/ui" | tee "$work/ui.log"
grep -q 'PASS FSEvents' "$work/ui.log"
echo "PASS offline unit and AppKit demo checks; no account queried."
