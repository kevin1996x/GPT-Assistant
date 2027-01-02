#!/bin/bash
# Package a verified, public (default art) Apple Silicon build. Does not install anything.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $# -eq 0 ]] || { echo "Usage: bash scripts/package-macos.sh" >&2; exit 2; }
app="$PWD/build/private/RemielleUsage.app.backup"
info="$app/Contents/Info.plist"
[[ -d "$app" && ! -L "$app" && "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$info")" == local.remielle.usage ]] || exit 1
/usr/bin/codesign --verify --deep --strict "$app"
[[ "$(/usr/bin/lipo -archs "$app/Contents/MacOS/RemielleUsage")" == arm64 ]] || exit 1
version="$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$info")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 1
[[ "$(/usr/bin/plutil -extract GPTAssistantPrivateLumen raw "$info" 2>/dev/null || true)" != true ]] || { echo 'Private icon detected; public package refused.' >&2; exit 1; }
[[ "$(/usr/bin/plutil -extract GPTAssistantPrivateAppIcon raw "$info" 2>/dev/null || true)" == false ]] || { echo 'Private app icon detected; public package refused.' >&2; exit 1; }
[[ ! -e "$app/Contents/Resources/Remielle-AppIcon.icns" && ! -L "$app/Contents/Resources/Remielle-AppIcon.icns" ]] || { echo 'Private app icon resource detected; public package refused.' >&2; exit 1; }
if /usr/bin/plutil -extract CFBundleIconFile raw "$info" >/dev/null 2>&1 || /usr/bin/plutil -extract CFBundleIconName raw "$info" >/dev/null 2>&1; then
    echo 'Unexpected app icon metadata; public package refused.' >&2; exit 1
fi
# Prevent accidentally shipping a private user-supplied icon. Compare to the
# independently generated public demo graphic before creating any archive.
work="$(mktemp -d "${TMPDIR:-/tmp}/gpt-assistant-pack.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
python3 scripts/make-demo-assets.py "$work/public-fixture"
/usr/bin/cmp -s "$app/Contents/Resources/lumen.png" "$work/public-fixture/lumen.png" || { echo 'Private icon detected; public package refused.' >&2; exit 1; }
root="$work/GPT-Assistant-$version"
mkdir -p "$root/scripts" "$root/docs" "$root/Windows/docs"
/usr/bin/ditto "$app" "$root/RemielleUsage.app"
cp install.command '安装说明.txt' README.md README.en.md LICENSE NOTICE.md "$root/"
cp scripts/install.sh scripts/resume.command scripts/stop.command scripts/show-card.command "$root/scripts/"
cp -R docs/. "$root/docs/"
cp Windows/README.md "$root/Windows/README.md"
cp Windows/docs/VALIDATION.md "$root/Windows/docs/VALIDATION.md"
# Native pets are optional input. Never auto-import or overwrite user pets.
cp -R pets "$root/pets"
chmod 755 "$root/install.command" "$root/scripts/"*.command "$root/scripts/install.sh"
/usr/bin/codesign --verify --deep --strict "$root/RemielleUsage.app"
mkdir -p build/ci
out="$PWD/build/ci/GPT-Assistant-$version-macOS-arm64.zip"
[[ ! -e "$out" && ! -L "$out" ]] || { echo "Existing package preserved: $out" >&2; exit 1; }
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$root" "$out"
/usr/bin/unzip -tq "$out"
mkdir "$work/check"
/usr/bin/ditto -x -k "$out" "$work/check"
/usr/bin/codesign --verify --deep --strict "$work/check/GPT-Assistant-$version/RemielleUsage.app"
[[ -x "$work/check/GPT-Assistant-$version/install.command" && -x "$work/check/GPT-Assistant-$version/scripts/install.sh" ]] || exit 1
# Native pets ship inside the Mac archive. Check the extracted files byte for byte.
for pet in remielle xiaobai-a xiaobai-b2 xiaobai-seat; do
    for file in pet.json spritesheet.webp; do
        /usr/bin/cmp "pets/$pet/$file" "$work/check/GPT-Assistant-$version/pets/$pet/$file"
    done
done
(cd build/ci && /usr/bin/shasum -a 256 "$(basename "$out")" > SHA256SUMS.txt)
echo "Verified macOS archive: $out"
