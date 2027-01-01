#!/bin/bash
set -eu
app="$HOME/Applications/RemielleUsage.app"
service="gui/$(id -u)/local.remielle.usage"
if [[ ! -d "$app" || "$(/usr/bin/plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")" != 23 ]]; then
  echo "请先按使用说明安装共用助手 0.9.0（内部构建 23）。"
  exit 1
fi
/usr/bin/codesign --verify --strict "$app" || { echo "程序资源损坏，请从工作区重新复制已验证的助手。"; exit 1; }
# Only launchd starts the listener. Never start a second copy via open.
if ! /bin/launchctl print "$service" >/dev/null 2>&1; then
  echo "请先打开 Codex 并恢复用量提示。"
  exit 1
fi
/bin/launchctl kickstart "$service"
/bin/sleep 1
"$app/Contents/MacOS/RemielleUsage" --show-card
echo "请在用量卡上右键选择「匹配桌宠」。"
