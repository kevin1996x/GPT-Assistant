#!/bin/bash
# Default is an isolated, asset-independent demo for offline self-test.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
mode=demo
input=""
private_lumen=""
private_app_icon=""
demo_output=""
if [[ $# -eq 2 && "$1" == "--demo-output" ]]; then
    demo_output="$2"; shift 2
elif [[ $# -ge 2 && ( "$1" == "--assets" || "$1" == "--test-assets" ) ]]; then
    if [[ "$1" == "--test-assets" ]]; then mode=test-assets; else mode=private; fi
    input="$2"; shift 2
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --private-lumen) [[ $# -ge 2 && -z "$private_lumen" ]] || exit 2; private_lumen="$2"; shift 2 ;;
            --private-app-icon) [[ $# -ge 2 && -z "$private_app_icon" ]] || exit 2; private_app_icon="$2"; shift 2 ;;
            *) break ;;
        esac
    done
fi
if [[ $# -ne 0 || ( "$mode" == test-assets && ( -n "$private_lumen" || -n "$private_app_icon" ) ) ]]; then echo "Usage: bash scripts/build.sh [--demo-output PATH | --test-assets PATH | --assets PATH [--private-lumen LOCAL_PNG] [--private-app-icon LOCAL_ICNS]]" >&2; exit 2; fi
parent="$root/build/$mode"
if [[ -n "$demo_output" ]]; then
    # Explicit isolated demo route; production bundle identities are never used.
    [[ "$demo_output" = /* && ! -e "$demo_output" && ! -L "$demo_output" ]] || { echo "Fresh absolute demo output required" >&2; exit 2; }
    parent="$demo_output"
fi
mkdir -p "$parent"
app="$parent/RemielleUsage.app"
# Production-ID outputs never remain as discoverable loose .app bundles.
# A validated ZIP/local installer restores the real bundle basename.
if [[ "$mode" == private ]]; then app="$app.backup"; fi
[[ ! -e "$app" && ! -L "$app" ]] || { echo "Existing output preserved: $app" >&2; exit 1; }
work=$(mktemp -d "$parent/.build.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
bundle="$work/RemielleUsage.app"
if [[ "$mode" == private ]]; then bundle="$bundle.backup"; fi
stage="$bundle/Contents"
mkdir -p "$stage/MacOS" "$stage/Resources"
resources="$stage/Resources"
python3 scripts/make-demo-assets.py "$work/demo-assets"
# Public/default builds always use independently generated fixture art.
# A personal, locally supplied icon is an explicit opt-in and must not be distributed.
if [[ -n "$private_lumen" ]]; then
    [[ -f "$private_lumen" && ! -L "$private_lumen" ]] || { echo "Missing safe local icon" >&2; exit 1; }
    /usr/bin/python3 -c 'import sys,struct; f=open(sys.argv[1],"rb"); h=f.read(24); assert len(h)==24 and h[:8]==b"\x89PNG\r\n\x1a\n" and h[12:16]==b"IHDR"; w,h=struct.unpack(">II",h[16:24]); assert 1<=w<=512 and 1<=h<=512' "$private_lumen"
    cp "$private_lumen" "$resources/lumen.png"
else
    cp "$work/demo-assets/lumen.png" "$resources/lumen.png"
fi
if [[ -n "$private_app_icon" ]]; then
    [[ -f "$private_app_icon" && ! -L "$private_app_icon" ]] || { echo "Missing safe local app icon" >&2; exit 1; }
    bytes=$(/usr/bin/stat -f %z "$private_app_icon")
    (( bytes >= 16 && bytes <= 8388608 )) || { echo "Invalid ICNS size" >&2; exit 1; }
    cp "$private_app_icon" "$resources/Remielle-AppIcon.icns"
    /usr/bin/iconutil -c iconset "$resources/Remielle-AppIcon.icns" -o "$work/app-icon-check.iconset"
    [[ -f "$work/app-icon-check.iconset/icon_16x16.png" && -f "$work/app-icon-check.iconset/icon_512x512@2x.png" ]] || { echo "ICNS lacks retina icon sizes" >&2; exit 1; }
fi
if [[ "$mode" == demo ]]; then
  for id in remielle a b2 seat; do cp -R "$work/demo-assets/$id" "$resources/"; done
  bundleid=local.gptassistant.demo
else
  input="$(cd "$input" && pwd -P)"
  # Explicitly supplied local data is not included in Git. Only exact expected filenames are copied.
  for id in remielle a b2 seat; do
      [[ -d "$input/$id" && ! -L "$input/$id" ]] || { echo "Missing safe asset directory: $id" >&2; exit 1; }
      mkdir "$resources/$id"
      for file in mask.png atlas.webp timing.json; do
          [[ -f "$input/$id/$file" && ! -L "$input/$id/$file" ]] || { echo "Missing safe asset: $id/$file" >&2; exit 1; }
          cp "$input/$id/$file" "$resources/$id/"
      done
      if [[ "$id" != remielle ]]; then
          [[ -f "$input/$id/wave.webp" && ! -L "$input/$id/wave.webp" ]] || { echo "Missing wave: $id" >&2; exit 1; }
          cp "$input/$id/wave.webp" "$resources/$id/"
      fi
  done
  if [[ "$mode" == test-assets ]]; then bundleid=local.gptassistant.demo; else bundleid=local.remielle.usage; fi
fi
cat > "$stage/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>RemielleUsage</string>
<key>CFBundleDisplayName</key><string>RemielleUsage</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleIdentifier</key><string>$bundleid</string>
<key>CFBundleExecutable</key><string>RemielleUsage</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.5.0</string>
<key>CFBundleVersion</key><string>48</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSUIElement</key><true/>
<key>GPTAssistantDemo</key>$(if [[ "$mode" != private ]]; then echo '<true/>'; else echo '<false/>'; fi)
<key>GPTAssistantPrivateLumen</key>$(if [[ -n "$private_lumen" ]]; then echo '<true/>'; else echo '<false/>'; fi)
<key>GPTAssistantPrivateAppIcon</key>$(if [[ -n "$private_app_icon" ]]; then echo '<true/>'; else echo '<false/>'; fi)
$(if [[ -n "$private_app_icon" ]]; then echo '<key>CFBundleIconFile</key><string>Remielle-AppIcon.icns</string>'; fi)
</dict></plist>
PLIST
# Finder only accepts a localized display name if the unlocalized display name
# matches the on-disk basename. Keep the upgrade/launchd path unchanged.
for language in en zh-Hans zh-Hant Base; do
    mkdir -p "$resources/$language.lproj"
    cat > "$resources/$language.lproj/InfoPlist.strings" <<'STRINGS'
"CFBundleDisplayName" = "RemiMate";
"CFBundleName" = "RemiMate";
STRINGS
    /usr/bin/plutil -lint "$resources/$language.lproj/InfoPlist.strings"
done
cp Sources/RemielleUsage.swift "$work/main.swift"
inputs=()
if [[ "$mode" != private ]]; then inputs+=(-D REMIMATE_DEMO); fi
for file in Sources/*.swift; do
    [[ "$file" == Sources/RemielleUsage.swift ]] || inputs+=("$file")
done
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos15.0" "$work/main.swift" "${inputs[@]}" -o "$stage/MacOS/RemielleUsage"
mkdir -p "$stage/Helpers"
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos15.0" Sources/UpdateRelease.swift Sources/UpdateArchive.swift Sources/MacUpdateTransaction.swift Sources/MacUpdateJob.swift Tools/UpdateWorkerMain.swift -o "$stage/Helpers/GPTAssistantUpdateWorker"
/usr/bin/codesign --force --sign - "$stage/Helpers/GPTAssistantUpdateWorker"
/usr/bin/codesign --force --sign - "$bundle"
/usr/bin/codesign --verify --strict "$bundle"
/bin/mv "$bundle" "$app"
echo "Built $app ($mode); nothing installed or started."
