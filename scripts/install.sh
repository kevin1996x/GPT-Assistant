#!/bin/bash
# One-click per-user installation or upgrade. Do not change Codex/pet/privacy settings.
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/build/private/RemielleUsage.app"
if [[ -e "$PWD/RemielleUsage.app" || -L "$PWD/RemielleUsage.app" ]]; then app="$PWD/RemielleUsage.app"; fi
name=local.remielle.usage
dest="$HOME/Applications/RemielleUsage.app"
exe="$dest/Contents/MacOS/RemielleUsage"
plist="$HOME/Library/LaunchAgents/$name.plist"
gui="gui/$(id -u)"
service="$gui/$name"
die() { printf '安装未完成 / Installation stopped: %s\n' "$*" >&2; exit 1; }
exists() { [[ -e "$1" || -L "$1" ]]; }
field() { /usr/bin/plutil -extract "$1" raw "$2"; }
validate_app() {
    local target="$1" info="$1/Contents/Info.plist" build version
    [[ -d "$target" && ! -L "$target" && ! -L "$target/Contents" && ! -L "$info" && -f "$info" && -x "$target/Contents/MacOS/RemielleUsage" && ! -L "$target/Contents/MacOS" && ! -L "$target/Contents/MacOS/RemielleUsage" ]] || die "Invalid app bundle: $target"
    [[ "$(field CFBundleIdentifier "$info")" == "$name" ]] || die "Unexpected bundle ID"
    [[ "$(field CFBundleExecutable "$info")" == "RemielleUsage" ]] || die "Unexpected executable"
    build="$(field CFBundleVersion "$info")"
    version="$(field CFBundleShortVersionString "$info")"
    [[ "$build" =~ ^[1-9][0-9]{0,8}$ && "$version" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || die "Invalid version"
    /usr/bin/codesign --verify --deep --strict "$target" || die "Invalid code signature: $target"
}
validate_rule() {
    local rule="$1"
    [[ -f "$rule" && ! -L "$rule" ]] || die "Unexpected launch rule: $rule"
    [[ "$(field Label "$rule")" == "$name" && "$(field ProgramArguments.0 "$rule")" == "$exe" ]] || die "Foreign launch rule; preserved"
    if field ProgramArguments.1 "$rule" >/dev/null 2>&1 || field Program "$rule" >/dev/null 2>&1; then
        die "Unexpected launch rule arguments; preserved"
    fi
}
host_running() {
    # AppKit process list, not Apple Events, screen capture, or Codex data.
    [[ "$(/usr/bin/osascript -l JavaScript -e 'ObjC.import("AppKit"); function run() { return $.NSRunningApplication.runningApplicationsWithBundleIdentifier("com.openai.codex").count > 0 ? "running" : "closed"; }' 2>/dev/null || true)" == running ]]
}
job_running() { /bin/launchctl print "$service" 2>/dev/null | grep -Eq '^[[:space:]]*state = running[[:space:]]*$'; }
job_owned() {
    local job
    job="$(/bin/launchctl print "$service" 2>/dev/null)" || return 1
    printf '%s\n' "$job" | sed 's/^[[:space:]]*//' | grep -Fxq "path = $plist" &&
    printf '%s\n' "$job" | sed 's/^[[:space:]]*//' | grep -Fxq "program = $exe"
}
for dir in "$HOME/Applications" "$HOME/Library" "$HOME/Library/LaunchAgents"; do
    if exists "$dir"; then [[ -d "$dir" && ! -L "$dir" ]] || die "Unexpected directory: $dir"; fi
done
validate_app "$app"
[[ "$(field GPTAssistantDemo "$app/Contents/Info.plist")" == false ]] || die "Demo bundle cannot be installed"
new_build="$(field CFBundleVersion "$app/Contents/Info.plist")"
new_version="$(field CFBundleShortVersionString "$app/Contents/Info.plist")"

mkdir -p "$HOME/Applications" "$HOME/Library/LaunchAgents"
lock="$HOME/Applications/.gpt-assistant-install.lock"
mkdir "$lock" || die "Another installation may be in progress: $lock"
stage=""; backup=""; old_moved=false; new_moved=false; created_plist=false
old_unloaded=false; bootstrap_attempted=false; success=false
was_loaded=false; was_running=false; paused=false; upgrade=false
cleanup() {
    local status=$? restored=true
    trap - EXIT
    set +e
    if [[ "$success" == false ]]; then
        if [[ "$bootstrap_attempted" == true ]] && /bin/launchctl print "$service" >/dev/null 2>&1; then
            if job_owned; then
                /bin/launchctl bootout "$service" >/dev/null 2>&1 || restored=false
            else
                restored=false
            fi
        fi
        if [[ "$new_moved" == true && "$restored" == true ]]; then
            for attempt in 1 2 3 4 5; do
                if ! /usr/bin/pgrep -u "$(id -u)" -x RemielleUsage >/dev/null; then break; fi
                /bin/sleep 1
            done
            if /usr/bin/pgrep -u "$(id -u)" -x RemielleUsage >/dev/null; then restored=false; fi
        fi
        if [[ "$new_moved" == true && "$restored" == true ]]; then
            mv "$dest" "$stage/failed.app" || restored=false
        fi
        if [[ "$created_plist" == true && "$restored" == true ]]; then
            mv "$plist" "$stage/failed.plist" || restored=false
        fi
        if [[ "$old_moved" == true && "$restored" == true ]]; then
            ! exists "$dest" && mv "$backup/RemielleUsage.app" "$dest" || restored=false
        fi
        if [[ "$old_unloaded" == true && "$restored" == true ]]; then
            /bin/launchctl bootstrap "$gui" "$plist" >/dev/null 2>&1 || restored=false
            if [[ "$restored" == true && "$was_running" == true ]] && host_running; then
                /bin/launchctl kickstart "$service" >/dev/null 2>&1 || restored=false
            fi
        fi
        if [[ "$restored" == false ]]; then
            printf 'Automatic rollback incomplete. Do not reinstall. Recovery: %s %s\n' "$backup" "$stage" >&2
        else
            [[ -z "$stage" ]] || /bin/rm -rf -- "$stage"
            [[ -z "$backup" ]] || echo "Backup records: $backup"
        fi
    else
        [[ -z "$stage" ]] || /bin/rm -rf -- "$stage"
    fi
    rmdir "$lock"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if exists "$plist" && exists "$plist.disabled"; then die "Multiple launch rules; preserved"; fi
if exists "$plist.disabled"; then paused=true; fi
if exists "$dest"; then
    upgrade=true
    validate_app "$dest"
    old_build="$(field CFBundleVersion "$dest/Contents/Info.plist")"
    (( new_build >= old_build )) || die "Downgrade refused"
    if [[ "$paused" == true ]]; then validate_rule "$plist.disabled"; else validate_rule "$plist"; fi
elif exists "$plist" || exists "$plist.disabled"; then
    die "Partial installation; preserved"
fi
if /bin/launchctl print "$service" >/dev/null 2>&1; then
    [[ "$upgrade" == true && "$paused" == false ]] && job_owned || die "Foreign or inconsistent running service; preserved"
    was_loaded=true
    if job_running; then was_running=true; fi
fi
if [[ "$was_loaded" == false ]] && /usr/bin/pgrep -u "$(id -u)" -x RemielleUsage >/dev/null; then
    die "Close the separately running helper before installing"
fi

# Stage on the destination filesystem and verify before stopping the current helper.
stage="$(mktemp -d "$HOME/Applications/.gpt-assistant-install.XXXXXXXX")"
chmod 700 "$stage"
/usr/bin/ditto "$app" "$stage/RemielleUsage.app"
validate_app "$stage/RemielleUsage.app"
[[ "$(field CFBundleVersion "$stage/RemielleUsage.app/Contents/Info.plist")" == "$new_build" ]] || die "Staged version mismatch"
if [[ "$upgrade" == true ]]; then
    backup_root="$HOME/Applications/GPT Assistant Backups"
    if exists "$backup_root"; then [[ -d "$backup_root" && ! -L "$backup_root" ]] || die "Unexpected backup path"; fi
    mkdir -p "$backup_root"
    backup="$(mktemp -d "$backup_root/build-$old_build.XXXXXXXX")"
    chmod 700 "$backup"
    if [[ "$paused" == true ]]; then cp -p "$plist.disabled" "$backup/$name.plist.disabled"; else cp -p "$plist" "$backup/$name.plist"; fi
else
    /usr/bin/plutil -create xml1 "$stage/service.plist"
    /usr/bin/plutil -insert Label -string "$name" "$stage/service.plist"
    /usr/bin/plutil -insert ProgramArguments -json '[]' "$stage/service.plist"
    /usr/bin/plutil -insert ProgramArguments.0 -string "$exe" "$stage/service.plist"
    /usr/bin/plutil -insert WatchPaths -json '[]' "$stage/service.plist"
    /usr/bin/plutil -insert WatchPaths.0 -string "$HOME/Library/Application Support/Codex" "$stage/service.plist"
    /usr/bin/plutil -insert RunAtLoad -bool false "$stage/service.plist"
    /usr/bin/plutil -insert LimitLoadToSessionType -string Aqua "$stage/service.plist"
    /usr/bin/plutil -insert ProcessType -string Interactive "$stage/service.plist"
    /usr/bin/plutil -lint "$stage/service.plist"
fi

if [[ "$was_loaded" == true ]]; then
    /bin/launchctl bootout "$service"
    old_unloaded=true
fi
for attempt in 1 2 3 4 5; do
    if ! /usr/bin/pgrep -u "$(id -u)" -x RemielleUsage >/dev/null; then break; fi
    /bin/sleep 1
done
if /usr/bin/pgrep -u "$(id -u)" -x RemielleUsage >/dev/null; then die "Helper is still running; preserved"; fi
if [[ "$upgrade" == true ]]; then
    mv "$dest" "$backup/RemielleUsage.app"; old_moved=true
fi
! exists "$dest" || die "Destination changed during installation"
mv "$stage/RemielleUsage.app" "$dest"; new_moved=true
validate_app "$dest"
if [[ "$upgrade" == false ]]; then
    (umask 077; set -o noclobber; cat "$stage/service.plist" > "$plist")
    created_plist=true
fi

if [[ "$paused" == false ]]; then
    bootstrap_attempted=true
    /bin/launchctl bootstrap "$gui" "$plist"
    if host_running; then
        /bin/launchctl kickstart "$service"
        for attempt in 1 2 3 4 5; do
            if job_running; then break; fi
            /bin/sleep 1
        done
        if host_running; then
            job_running || die "Helper did not start"
            /bin/sleep 1
            "$exe" --show-card || echo "卡片未打开；请运行 scripts/show-card.command。"
        fi
    fi
fi
success=true
printf '安装完成 / Installed GPT Assistant %s (build %s)\n' "$new_version" "$new_build"
if [[ "$paused" == true ]]; then
    echo "已保留暂停状态；如需恢复，请打开 Codex 并运行 scripts/resume.command。"
elif ! job_running; then
    echo "助手已就绪；打开 Codex 后可运行 scripts/show-card.command。"
fi
[[ -z "$backup" ]] || printf '旧版备份 / Previous version: %s\n' "$backup"
