#!/bin/bash
# Offline regression. Never call --live or install a launch agent.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/gpt-assistant-tests.XXXXXXXX")
echo "Isolated test results: $work"
PYTHONDONTWRITEBYTECODE=1 python3 Tests/UpdateManifestScriptTests.py
PYTHONDONTWRITEBYTECODE=1 python3 Tests/StatisticsScopeTests.py
PYTHONDONTWRITEBYTECODE=1 python3 Tests/TokenDetailUIWiringTests.py
PYTHONDONTWRITEBYTECODE=1 python3 Tests/AvoidanceWiringTests.py
python3 Tests/ThemeContrastTests.py --mac-only
python3 Tests/ChartContrastTests.py
python3 scripts/make-demo-assets.py "$work/assets"
xcrun swiftc -swift-version 5 Sources/StatusMenuArtwork.swift Tests/StatusMenuArtworkTests.swift -o "$work/status-artwork"
"$work/status-artwork" "$work/assets/lumen.png"
awk '/^let iso = /{exit} {print}' Sources/RemielleUsage.swift > "$work/Models.swift"
xcrun swiftc -swift-version 5 "$work/Models.swift" Sources/LiveQuota.swift Tests/QuotaTests.swift -o "$work/quota"
xcrun swiftc -swift-version 5 Sources/MessageAvoidance.swift Tests/MessageAvoidanceTests.swift -o "$work/message-avoidance"
xcrun swiftc -swift-version 5 Sources/SingleInstance.swift Tests/SingleInstanceTests.swift -o "$work/single-instance"
"$work/single-instance"
"$work/message-avoidance"
# Isolate the actual pure placement implementation without creating a GUI.
{ printf 'import Foundation\n'; awk '/^let width:CGFloat=/{print;next} /^let compactHeight:CGFloat=/{print;next} /^struct Placement:Equatable/{copy=1} /^func appKitRect\(/{copy=0} copy{print}' Sources/RemielleUsage.swift; } > "$work/IndependentPlacement.swift"
xcrun swiftc -swift-version 5 "$work/IndependentPlacement.swift" Sources/MessageAvoidance.swift Tests/IndependentPlacementTests.swift -o "$work/independent-placement"
"$work/independent-placement"
xcrun swiftc -swift-version 5 Sources/RunMode.swift Tests/RunModeTests.swift -o "$work/run-mode"
"$work/run-mode"
xcrun swiftc -swift-version 5 Sources/RunMode.swift Tests/StatusIconTests.swift -o "$work/status-icon"
"$work/status-icon"
xcrun swiftc -swift-version 5 Sources/IndependentDockPlacement.swift Tests/IndependentDockTests.swift -o "$work/independent-dock"
"$work/independent-dock"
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
xcrun swiftc -swift-version 5 -parse-as-library Sources/StatisticsOptions.swift Tests/StatisticsOptionsTests.swift -o "$work/stats-options"
"$work/stats-options"
xcrun swiftc -swift-version 5 Sources/StatisticsOptions.swift Sources/TokenUsage.swift Sources/TokenDetailAccounting.swift Sources/PlusExhaustion.swift Tests/PlusExhaustionTests.swift -o "$work/plus-exhaustion"
"$work/plus-exhaustion"
xcrun swiftc -parse-as-library -swift-version 5 Sources/SubscriptionDate.swift Tests/SubscriptionDateTests.swift -o "$work/subscription-date"
"$work/subscription-date"
xcrun swiftc -swift-version 5 Sources/StatisticsOptions.swift Sources/TokenUsage.swift Sources/TokenDetailAccounting.swift Sources/Motion.swift Sources/TokenDailyHistory.swift Tests/TokenDailyTests.swift -o "$work/token-daily"
"$work/token-daily"
xcrun swiftc -swift-version 5 Sources/StatisticsOptions.swift Sources/TokenUsage.swift Sources/TokenDetailAccounting.swift Tests/TokenDetailAccountingTests.swift -o "$work/token-details"
xcrun swiftc -swift-version 5 Sources/StatisticsOptions.swift Sources/TokenUsage.swift Sources/TokenDetailAccounting.swift Sources/Motion.swift Sources/SessionTitleIndex.swift Tests/SessionTitleTests.swift -o "$work/session-titles"
"$work/session-titles"
"$work/token-details"
xcrun swiftc -swift-version 5 Sources/StatisticsOptions.swift Sources/TokenUsage.swift Sources/TokenDetailAccounting.swift Tests/TokenUsageTests.swift -o "$work/token-usage"
"$work/token-usage"
# Exercise the real observer without launching AppKit or observing user files.
{ awk '/^func color\(/{exit} {print}' Sources/RemielleUsage.swift; cat Tests/TokenObservationTests.swift; } > "$work/main.swift"
xcrun swiftc -swift-version 5 Sources/StatisticsOptions.swift Sources/TokenUsage.swift Sources/TokenDetailAccounting.swift Sources/Motion.swift "$work/main.swift" -o "$work/token-observer"
"$work/token-observer"
xcrun swiftc -swift-version 5 Sources/StatisticsOptions.swift Sources/TokenUsage.swift Sources/TokenDetailAccounting.swift Sources/Motion.swift Tests/MotionTests.swift -o "$work/motion"
"$work/motion" "$work/assets/remielle/timing.json"
xcrun swiftc -swift-version 5 Sources/StatisticsOptions.swift Sources/TokenUsage.swift Sources/TokenDetailAccounting.swift Sources/Motion.swift Tests/SessionSafetyTests.swift -o "$work/sessions"
"$work/sessions"
xcrun swiftc -swift-version 5 Sources/HeadArea.swift Sources/MessageAvoidance.swift Tests/AlphaTests.swift -o "$work/alpha"
"$work/alpha"
for fixture in IPCheck IPPanelState; do
    xcrun swiftc -swift-version 5 Sources/IPCheck*.swift Sources/IPPublicAddress.swift "Tests/${fixture}Tests.swift" -o "$work/$fixture"
    "$work/$fixture"
done
xcrun swiftc -swift-version 5 Sources/ResetNotice*.swift Tests/ResetNoticeTests.swift -o "$work/reset"
"$work/reset"
xcrun swiftc -swift-version 5 Sources/StatisticsOptions.swift Sources/PublicUtility.swift Sources/OpenAIServiceStatus.swift Tests/OpenAIServiceStatusTests.swift -o "$work/openai-status"
"$work/openai-status"
# Always compile the current source into a fresh demo bundle. Reusing yesterday's
# signed demo would make passing UI fixtures falsely look like a new build.
bash scripts/build.sh --demo-output "$work/demo"
demo="$work/demo/RemielleUsage.app"
test "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$demo/Contents/Info.plist")" = local.gptassistant.demo
test "$(/usr/bin/plutil -extract GPTAssistantDemo raw "$demo/Contents/Info.plist")" = true
test "$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$demo/Contents/Info.plist")" = 1.5.0
test "$(/usr/bin/plutil -extract CFBundleVersion raw "$demo/Contents/Info.plist")" = 48
/usr/bin/codesign --verify --strict "$demo"
xcrun swiftc -swift-version 5 -parse-as-library Tests/BrandNameTests.swift -o "$work/brand"
"$work/brand" "$demo"
mkdir "$work/ui"
"$demo/Contents/MacOS/RemielleUsage" --test "$work/ui" | tee "$work/ui.log"
grep -q 'PASS FSEvents' "$work/ui.log"
echo "PASS offline unit and AppKit demo checks; no account queried."
