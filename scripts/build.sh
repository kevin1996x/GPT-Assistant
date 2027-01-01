#!/bin/bash
# Default is an isolated, asset-independent demo for offline self-test.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
mode=demo
input=""
private_lumen=""
if [[ $# -ge 2 && "$1" == "--assets" ]]; then
    mode=private; input="$2"; shift 2
    if [[ $# -eq 2 && "$1" == "--private-lumen" ]]; then
        private_lumen="$2"; shift 2
    fi
fi
if [[ $# -ne 0 ]]; then echo "Usage: bash scripts/build.sh [--assets PATH [--private-lumen LOCAL_PNG]]" >&2; exit 2; fi
parent="$root/build/$mode"
mkdir -p "$parent"
app="$parent/RemielleUsage.app"
[[ ! -e "$app" && ! -L "$app" ]] || { echo "Existing output preserved: $app" >&2; exit 1; }
work=$(mktemp -d "$parent/.build.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
stage="$work/RemielleUsage.app/Contents"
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
  bundleid=local.remielle.usage
fi
cat > "$stage/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>RemielleUsage</string>
<key>CFBundleDisplayName</key><string>GPT Assistant</string>
<key>CFBundleIdentifier</key><string>$bundleid</string>
<key>CFBundleExecutable</key><string>RemielleUsage</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.2.0</string>
<key>CFBundleVersion</key><string>27</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSUIElement</key><true/>
<key>GPTAssistantDemo</key>$(if [[ "$mode" == demo ]]; then echo '<true/>'; else echo '<false/>'; fi)
</dict></plist>
PLIST
cp Sources/RemielleUsage.swift "$work/main.swift"
inputs=()
for file in Sources/*.swift; do
    [[ "$file" == Sources/RemielleUsage.swift ]] || inputs+=("$file")
done
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos15.0" "$work/main.swift" "${inputs[@]}" -o "$stage/MacOS/RemielleUsage"
/usr/bin/codesign --force --sign - "$work/RemielleUsage.app"
/usr/bin/codesign --verify --strict "$work/RemielleUsage.app"
/bin/mv "$work/RemielleUsage.app" "$app"
echo "Built $app ($mode); nothing installed or started."
