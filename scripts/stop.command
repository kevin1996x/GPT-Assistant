#!/bin/bash
set -euo pipefail
label="local.remielle.usage"
plist="$HOME/Library/LaunchAgents/$label.plist"
disabled="$plist.disabled"
gui="gui/$(id -u)"
if [[ ! -e "$plist" && ! -L "$plist" ]]; then echo '启动规则已停用。'; exit 0; fi
[[ -f "$plist" && ! -L "$plist" && ! -e "$disabled" && ! -L "$disabled" ]] || { echo '启动规则或备份有冲突，未改动。' >&2; exit 1; }
test "$(/usr/bin/plutil -extract Label raw "$plist")" = "$label"
test "$(/usr/bin/plutil -extract ProgramArguments.0 raw "$plist")" = "$HOME/Applications/RemielleUsage.app/Contents/MacOS/RemielleUsage"
if /bin/launchctl print "$gui/$label" >/dev/null 2>&1; then
    /bin/launchctl bootout "$gui/$label"
fi
/bin/mv -n "$plist" "$disabled"
test ! -e "$plist" && test -f "$disabled"
echo '已停用 GPT Assistant，桌宠不受影响。'
