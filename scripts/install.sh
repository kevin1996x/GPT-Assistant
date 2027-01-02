#!/bin/bash
# One-click per-user installation or upgrade. Do not change Codex/pet/privacy settings.
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/build/private/RemielleUsage.app.backup"
if [[ -e "$PWD/RemielleUsage.app" || -L "$PWD/RemielleUsage.app" ]]; then app="$PWD/RemielleUsage.app"; fi
name=local.remielle.usage
dest="$HOME/Applications/RemielleUsage.app"
exe="$dest/Contents/MacOS/RemielleUsage"
plist="$HOME/Library/LaunchAgents/$name.plist"
gui="gui/$(id -u)"
service="$gui/$name"
die() { printf '安装未完成 / Installation stopped: %s\n' "$*" >&2; exit 1; }
exists() { [[ -e "$1" || -L "$1" ]]; }
expected_version=""; expected_build=""
if [[ $# -ne 0 ]]; then
    [[ $# -eq 3 && "$1" == --update-from && "$2" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$3" =~ ^[1-9][0-9]{0,8}$ ]] || die "Invalid installer arguments"
    expected_version="$2"; expected_build="$3"
fi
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
# Create/check one directory at a time. No symlink traversal or group/world
# writable path; the backed-up app is renamed with a non-.app suffix.
private_directory() {
    local dir="$1" mode uid
    if exists "$dir"; then [[ -d "$dir" && ! -L "$dir" ]] || die "Unsafe private directory: $dir"
    else (umask 077; mkdir "$dir") || die "Cannot create private directory: $dir"; fi
    uid=$(/usr/bin/stat -f %u "$dir"); mode=$(/usr/bin/stat -f %Lp "$dir")
    [[ "$uid" == "$(id -u)" && "$mode" =~ ^[0-7]{3,4}$ ]] || die "Unexpected private directory owner/mode"
    (( (8#$mode & 022)==0 )) || die "Writable private directory: $dir"
}
artwork_directory() {
    local dir
    for dir in "$HOME/Library/Application Support" "$HOME/Library/Application Support/GPT Assistant" "$HOME/Library/Application Support/GPT Assistant/Local Artwork"; do
        private_directory "$dir"
    done
}
# Only a bounded PNG resource from a previously verified app can be copied.
# This local-only migration never mutates or re-signs a release bundle.
valid_lumen() {
    local file="$1" size header w h
    [[ -f "$file" && ! -L "$file" ]] || return 1
    size=$(/usr/bin/stat -f %z "$file") || return 1
    [[ "$size" =~ ^[0-9]+$ ]] && (( size>=24 && size<=4194304 )) || return 1
    header=$(/usr/bin/od -An -v -tu1 -N24 "$file") || return 1
    set -- $header
    [[ $# == 24 ]] || return 1
    [[ "$1 $2 $3 $4 $5 $6 $7 $8 $9 ${10} ${11} ${12} ${13} ${14} ${15} ${16}" == "137 80 78 71 13 10 26 10 0 0 0 13 73 72 68 82" ]] || return 1
    w=$(( ${17}*16777216+${18}*65536+${19}*256+${20} ))
    h=$(( ${21}*16777216+${22}*65536+${23}*256+${24} ))
    (( w>=1 && w<=512 && h>=1 && h<=512 ))
}
preserve_lumen() {
    local old_app="$1" new_app="$2" previous candidate old_marker new_marker dir local_icon temp
    previous="$old_app/Contents/Resources/lumen.png"
    candidate="$new_app/Contents/Resources/lumen.png"
    [[ "$(field GPTAssistantPrivateLumen "$new_app/Contents/Info.plist" 2>/dev/null || true)" != true ]] || return 0
    old_marker="$(field GPTAssistantPrivateLumen "$old_app/Contents/Info.plist" 2>/dev/null || true)"
    # 1.2 and earlier did not mark locally supplied icons. If its old image
    # differs from the verified public candidate, retain it as local artwork.
    if [[ "$old_marker" != true ]]; then
        [[ -z "$old_marker" && "$(field CFBundleShortVersionString "$old_app/Contents/Info.plist")" == 1.2.0 ]] || return 0
    fi
    exists "$previous" || return 0
    valid_lumen "$previous" && valid_lumen "$candidate" || die "Cannot safely preserve existing local artwork"
    /usr/bin/cmp -s "$previous" "$candidate" && return 0
    artwork_directory
    dir="$HOME/Library/Application Support/GPT Assistant/Local Artwork"
    local_icon="$dir/lumen.png"
    if exists "$local_icon"; then
        valid_lumen "$local_icon" || die "Existing local artwork cannot be safely preserved"
        return 0 # Never overwrite a user's existing independent local choice.
    fi
    temp="$(mktemp "$dir/.lumen.XXXXXXXX")" || die "Cannot stage local artwork"
    if ! cp "$previous" "$temp" || ! chmod 600 "$temp" || ! valid_lumen "$temp" || ! /usr/bin/cmp -s "$previous" "$temp" || ! ln "$temp" "$local_icon"; then
        /bin/rm -f "$temp";die "Cannot atomically preserve local artwork"
    fi
    /bin/rm -f "$temp"
}
valid_icns() {
    local file="$1" size header declared
    [[ -f "$file" && ! -L "$file" ]] || return 1
    size=$(/usr/bin/stat -f %z "$file") || return 1
    [[ "$size" =~ ^[0-9]+$ ]] && (( size>=16 && size<=8388608 )) || return 1
    header=$(/usr/bin/od -An -v -tu1 -N8 "$file") || return 1
    set -- $header
    [[ $# == 8 && "$1 $2 $3 $4" == "105 99 110 115" ]] || return 1
    declared=$(( $5*16777216+$6*65536+$7*256+$8 ))
    (( declared==size ))
}
preserve_app_icon() {
    local old_app="$1" new_app="$2" previous dir local_icon temp
    [[ "$(field GPTAssistantPrivateAppIcon "$new_app/Contents/Info.plist" 2>/dev/null || true)" != true ]] || return 0
    [[ "$(field GPTAssistantPrivateAppIcon "$old_app/Contents/Info.plist" 2>/dev/null || true)" == true ]] || return 0
    [[ "$(field CFBundleIconFile "$old_app/Contents/Info.plist")" == Remielle-AppIcon.icns ]] || die "Unexpected private app icon filename"
    previous="$old_app/Contents/Resources/Remielle-AppIcon.icns"
    valid_icns "$previous" || die "Cannot safely preserve private app icon"
    artwork_directory
    dir="$HOME/Library/Application Support/GPT Assistant/Local Artwork"
    local_icon="$dir/Remielle-AppIcon.icns"
    if exists "$local_icon"; then
        valid_icns "$local_icon" || die "Existing local app icon cannot be safely preserved"
        return 0
    fi
    temp="$(mktemp "$dir/.app-icon.XXXXXXXX")" || die "Cannot stage local app icon"
    if ! cp "$previous" "$temp" || ! chmod 600 "$temp" || ! valid_icns "$temp" || ! /usr/bin/cmp -s "$previous" "$temp" || ! ln "$temp" "$local_icon"; then
        /bin/rm -f "$temp";die "Cannot atomically preserve private app icon"
    fi
    /bin/rm -f "$temp"
}
validate_rule() {
    local rule="$1"
    [[ -f "$rule" && ! -L "$rule" ]] || die "Unexpected launch rule: $rule"
    [[ "$(field Label "$rule")" == "$name" && "$(field ProgramArguments.0 "$rule")" == "$exe" ]] || die "Foreign launch rule; preserved"
    if field ProgramArguments.1 "$rule" >/dev/null 2>&1 || field Program "$rule" >/dev/null 2>&1; then
        die "Unexpected launch rule arguments; preserved"
    fi
}
should_start() {
    [[ "$(/usr/bin/defaults read local.remielle.usage runMode.v1 2>/dev/null || true)" == independent ]] && return 0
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
            ! exists "$dest" && mv "$backup/RemielleUsage.app.backup" "$dest" || restored=false
        fi
        if [[ "$old_unloaded" == true && "$restored" == true ]]; then
            /bin/launchctl bootstrap "$gui" "$plist" >/dev/null 2>&1 || restored=false
            if [[ "$restored" == true && "$was_running" == true ]] && should_start; then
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
    if [[ -n "$expected_version" ]]; then
        [[ "$(field CFBundleShortVersionString "$dest/Contents/Info.plist")" == "$expected_version" && "$old_build" == "$expected_build" ]] || die "Installed version changed"
        (( new_build > old_build )) || die "Update must increase build"
    fi
    if [[ "$paused" == true ]]; then validate_rule "$plist.disabled"; else validate_rule "$plist"; fi
elif [[ -n "$expected_version" ]]; then
    die "Original installation missing"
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
    preserve_lumen "$dest" "$stage/RemielleUsage.app"
    preserve_app_icon "$dest" "$stage/RemielleUsage.app"
    backup_root="$HOME/Library/Application Support/GPT Assistant/Backups"
    for dir in "$HOME/Library/Application Support" "$HOME/Library/Application Support/GPT Assistant" "$backup_root"; do
        private_directory "$dir"
    done
    [[ "$(/usr/bin/stat -f %Lp "$backup_root")" == 700 ]] || die "Backup directory must be private (0700)"
    [[ "$(/usr/bin/stat -f %d "$backup_root")" == "$(/usr/bin/stat -f %d "$HOME/Applications")" ]] || die "Backup must be on installed app filesystem"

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

# An old build can have a manually started duplicate outside launchd. Only
# during a verified upgrade of the owned loaded service, gently stop exact
# same-user installed-path instances. Unknown/foreign processes still block.
stop_owned_installed_helpers() {
    local pid uid command started again
    while IFS= read -r pid; do
        [[ "$pid" =~ ^[1-9][0-9]*$ ]] || continue
        uid=$(/bin/ps -p "$pid" -o uid= 2>/dev/null) || continue
        [[ "$uid" =~ ^[[:space:]]*$(id -u)[[:space:]]*$ ]] || continue
        command=$(/bin/ps -ww -p "$pid" -o comm= 2>/dev/null) || continue
        [[ "$command" == "$exe" ]] || continue
        started=$(/bin/ps -p "$pid" -o lstart= 2>/dev/null) || continue
        [[ -n "$started" ]] || continue
        again=$(/bin/ps -p "$pid" -o lstart= 2>/dev/null) || continue
        [[ "$started" == "$again" ]] || continue
        command=$(/bin/ps -ww -p "$pid" -o comm= 2>/dev/null) || continue
        [[ "$command" == "$exe" ]] || continue
        uid=$(/bin/ps -p "$pid" -o uid= 2>/dev/null) || continue
        [[ "$uid" =~ ^[[:space:]]*$(id -u)[[:space:]]*$ ]] || continue
        /bin/kill -TERM "$pid" 2>/dev/null || true
    done < <(/usr/bin/pgrep -u "$(id -u)" -x RemielleUsage || true)
}
if [[ "$was_loaded" == true ]]; then
    /bin/launchctl bootout "$service"
    old_unloaded=true
    if [[ "$upgrade" == true ]]; then stop_owned_installed_helpers; fi
fi
for attempt in 1 2 3 4 5; do
    if ! /usr/bin/pgrep -u "$(id -u)" -x RemielleUsage >/dev/null; then break; fi
    /bin/sleep 1
done
if /usr/bin/pgrep -u "$(id -u)" -x RemielleUsage >/dev/null; then die "Helper is still running; preserved"; fi
if [[ "$upgrade" == true ]]; then
    mv "$dest" "$backup/RemielleUsage.app.backup"; old_moved=true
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
    if should_start; then
        /bin/launchctl kickstart "$service"
        for attempt in 1 2 3 4 5; do
            if job_running; then break; fi
            /bin/sleep 1
        done
        if should_start; then
            job_running || die "Helper did not start"
            /bin/sleep 1
            "$exe" --show-card || echo "卡片未打开；请运行 scripts/show-card.command。"
        fi
    fi
fi
success=true
printf '安装完成 / Installed RemiMate %s (build %s)\n' "$new_version" "$new_build"
if [[ "$paused" == true ]]; then
    echo "已保留暂停状态；如需恢复，请打开 Codex 并运行 scripts/resume.command。"
elif ! job_running; then
    echo "助手已就绪；打开 Codex 后可运行 scripts/show-card.command。"
fi
[[ -z "$backup" ]] || printf '旧版备份 / Previous version: %s\n' "$backup"
