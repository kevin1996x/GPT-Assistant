#!/bin/bash
# Explicitly run only after reviewing settings and privately supplied assets.
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/build/private/RemielleUsage.app"
# Release archives place the verified helper next to scripts/.
if [[ -d "$PWD/RemielleUsage.app" && ! -L "$PWD/RemielleUsage.app" ]]; then app="$PWD/RemielleUsage.app"; fi
name=local.remielle.usage
dest="$HOME/Applications/RemielleUsage.app"
plist="$HOME/Library/LaunchAgents/$name.plist"
for target in "$dest" "$plist" "$plist.disabled"; do
    [[ ! -e "$target" && ! -L "$target" ]] || { echo "Existing installation/backup preserved: $target" >&2; exit 1; }
done
[[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" == "$name" ]]
[[ "$(/usr/bin/plutil -extract GPTAssistantDemo raw "$app/Contents/Info.plist")" == "false" ]]
/usr/bin/codesign --verify --strict "$app"
gui="gui/$(id -u)"
if /bin/launchctl print "$gui/$name" >/dev/null 2>&1; then echo "Existing service preserved." >&2; exit 1; fi
temp="$(mktemp -d "${TMPDIR:-/tmp}/gpt-assistant-install.XXXXXXXX")"
createdApp=false; createdPlist=false; loaded=false; success=false
cleanup() {
    if [[ "$success" == false ]]; then
        if [[ "$loaded" == true ]]; then /bin/launchctl bootout "$gui/$name" >/dev/null 2>&1 || true; fi
        if [[ "$createdPlist" == true ]]; then /bin/rm -f -- "$plist"; fi
        if [[ "$createdApp" == true ]]; then /bin/rm -rf -- "$dest"; fi
    fi
    /bin/rm -rf -- "$temp"
}
trap cleanup EXIT
/usr/bin/plutil -create xml1 "$temp/service.plist"
/usr/bin/plutil -insert Label -string "$name" "$temp/service.plist"
/usr/bin/plutil -insert ProgramArguments -json '[]' "$temp/service.plist"
/usr/bin/plutil -insert ProgramArguments.0 -string "$dest/Contents/MacOS/RemielleUsage" "$temp/service.plist"
/usr/bin/plutil -insert WatchPaths -json '[]' "$temp/service.plist"
/usr/bin/plutil -insert WatchPaths.0 -string "$HOME/Library/Application Support/Codex" "$temp/service.plist"
/usr/bin/plutil -insert RunAtLoad -bool false "$temp/service.plist"
/usr/bin/plutil -insert LimitLoadToSessionType -string Aqua "$temp/service.plist"
/usr/bin/plutil -insert ProcessType -string Interactive "$temp/service.plist"
/usr/bin/plutil -lint "$temp/service.plist"
mkdir -p "$HOME/Applications" "$HOME/Library/LaunchAgents"
# Atomically reserve explicitly named targets instead of overwriting.
mkdir "$dest";createdApp=true
/usr/bin/ditto "$app" "$dest"
/usr/bin/codesign --verify --strict "$dest"
(set -o noclobber; cat "$temp/service.plist" > "$plist")
createdPlist=true
/bin/launchctl bootstrap "$gui" "$plist";loaded=true
# No kickstart here: the documented show-card/resume command is an explicit user action.
success=true
echo "Installed helper and user-level service. Review settings and start it when ready."
