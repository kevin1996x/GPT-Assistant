#!/bin/bash
set -euo pipefail
label="local.remielle.usage"
plist="$HOME/Library/LaunchAgents/$label.plist"
disabled="$plist.disabled"
app="$HOME/Applications/RemielleUsage.app"
gui="gui/$(id -u)"
candidate="$plist"
if [[ ! -e "$plist" && ! -L "$plist" ]]; then candidate="$disabled"
elif [[ -e "$disabled" || -L "$disabled" ]]; then echo '存在两个启动规则，请检查，未改动。' >&2;exit 1; fi
[[ -f "$candidate" && ! -L "$candidate" && -d "$app" && ! -L "$app" ]] || { echo '缺少有效的启动规则或应用。' >&2;exit 1; }
test "$(/usr/bin/plutil -extract Label raw "$candidate")" = "$label"
test "$(/usr/bin/plutil -extract ProgramArguments.0 raw "$candidate")" = "$app/Contents/MacOS/RemielleUsage"
test "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = "$label"
/usr/bin/codesign --verify --strict "$app"
restored=false
if [[ "$candidate" == "$disabled" ]]; then
    /bin/mv -n "$disabled" "$plist"
    test -f "$plist" && test ! -e "$disabled"
    restored=true
fi
if ! /bin/launchctl print "$gui/$label" >/dev/null 2>&1; then
    if ! /bin/launchctl bootstrap "$gui" "$plist"; then
        if [[ "$restored" == true ]]; then /bin/mv -n "$plist" "$disabled"; fi
        exit 1
    fi
fi
/bin/launchctl kickstart "$gui/$label"
echo '已恢复，助手仅在 Codex 桌面端运行期间常驻。'
