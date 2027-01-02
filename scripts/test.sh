#!/bin/bash
# Offline regression. Never call --live or install a launch agent.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/gpt-assistant-tests.XXXXXXXX")
echo "Isolated test results: $work"
PYTHONDONTWRITEBYTECODE=1 python3 Tests/UpdateManifestScriptTests.py
python3 Tests/ThemeContrastTests.py --mac-only
python3 scripts/make-demo-assets.py "$work/assets"
awk '/^let iso = /{exit} {print}' Sources/RemielleUsage.swift > "$work/Models.swift"
xcrun swiftc -swift-version 5 "$work/Models.swift" Sources/LiveQuota.swift Tests/QuotaTests.swift -o "$work/quota"
xcrun swiftc -swift-version 5 Sources/MessageAvoidance.swift Tests/MessageAvoidanceTests.swift -o "$work/message-avoidance"
xcrun swiftc -swift-version 5 Sources/SingleInstance.swift Tests/SingleInstanceTests.swift -o "$work/single-instance"
"$work/single-instance"
"$work/message-avoidance"
xcrun swiftc -swift-version 5 Sources/RunMode.swift Tests/RunModeTests.swift -o "$work/run-mode"
"$work/run-mode"
xcrun swiftc -swift-version 5 Sources/CardPresentation.swift Tests/CardPresentationTests.swift -o "$work/card-presentation"
"$work/card-presentation"
xcrun swiftc -swift-version 5 Sources/UpdateRelease.swift Tests/UpdateTests.swift -o "$work/update"
xcrun swiftc -swift-version 5 Sources/UpdateRelease.swift Sources/UpdateArchive.swift Tests/UpdateArchiveTests.swift -o "$work/archive-preflight"
"$work/archive-preflight"
xcrun swiftc -swift-version 5 Sources/UpdateRelease.swift Sources/UpdateArchive.swift Sources/MacUpdateTransaction.swift Tests/MacUpdateTransactionTests.swift -o "$work/update-transaction"
"$work/update-transaction"
"$work/update"
xcrun swiftc -swift-version 5 Sources/LocalLumen.swift Tests/LocalLumenTests.swift -o "$work/local-lumen"
"$work/local-lumen" "$work/assets"
"$work/quota"
xcrun swiftc -swift-version 5 Sources/Motion.swift Tests/MotionTests.swift -o "$work/motion"
"$work/motion" "$work/assets/remielle/timing.json"
xcrun swiftc -swift-version 5 Sources/Motion.swift Tests/SessionSafetyTests.swift -o "$work/sessions"
"$work/sessions"
xcrun swiftc -swift-version 5 Sources/HeadArea.swift Sources/MessageAvoidance.swift Tests/AlphaTests.swift -o "$work/alpha"
"$work/alpha"
# Always compile the current source into a fresh demo bundle. Reusing yesterday's
# signed demo would make passing UI fixtures falsely look like a new build.
bash scripts/build.sh --demo-output "$work/demo"
demo="$work/demo/RemielleUsage.app"
test "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$demo/Contents/Info.plist")" = local.gptassistant.demo
test "$(/usr/bin/plutil -extract GPTAssistantDemo raw "$demo/Contents/Info.plist")" = true
/usr/bin/codesign --verify --strict "$demo"
xcrun swiftc -swift-version 5 -parse-as-library Tests/BrandNameTests.swift -o "$work/brand"
"$work/brand" "$demo"
mkdir "$work/ui"
"$demo/Contents/MacOS/RemielleUsage" --test "$work/ui" | tee "$work/ui.log"
grep -q 'PASS FSEvents' "$work/ui.log"
echo "PASS offline unit and AppKit demo checks; no account queried."
