#!/bin/bash
set -euo pipefail
app="$HOME/Applications/RemielleUsage.app"
service="gui/$(id -u)/local.remielle.usage"
plist="$HOME/Library/LaunchAgents/local.remielle.usage.plist"
info="$app/Contents/Info.plist"
exe="$app/Contents/MacOS/RemielleUsage"
if [[ ! -d "$app" || -L "$app" || ! -x "$exe" || "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$info")" != local.remielle.usage || "$(/usr/bin/plutil -extract CFBundleExecutable raw "$info")" != RemielleUsage || "$(/usr/bin/plutil -extract GPTAssistantDemo raw "$info")" != false ]]; then
  echo "请先双击 install.command 安装助手。"
  exit 1
fi
/usr/bin/codesign --verify --deep --strict "$app" || { echo "程序资源损坏，请重新安装已验证的助手。"; exit 1; }
# Use AppKit process identity, not Apple Events or screen permissions.
if [[ "$(/usr/bin/defaults read local.remielle.usage runMode.v1 2>/dev/null || true)" != independent && "$(/usr/bin/osascript -l JavaScript -e 'ObjC.import("AppKit"); function run() { return $.NSRunningApplication.runningApplicationsWithBundleIdentifier("com.openai.codex").count > 0 ? "running" : "closed"; }' 2>/dev/null || true)" != running ]]; then
  echo "请先打开 Codex；若需独立运行，可在助手菜单中切换后再使用本命令。"
  exit 1
fi
# Only launchd starts the listener. Never start a second copy via open.
if ! job="$(/bin/launchctl print "$service" 2>/dev/null)"; then
  echo "用量提示未启用，请运行 scripts/resume.command。"
  exit 1
fi
printf '%s\n' "$job" | sed 's/^[[:space:]]*//' | grep -Fxq "path = $plist"
printf '%s\n' "$job" | sed 's/^[[:space:]]*//' | grep -Fxq "program = $exe"
/bin/launchctl kickstart "$service"
/bin/sleep 1
"$exe" --show-card
echo "已请求打开用量卡。"
